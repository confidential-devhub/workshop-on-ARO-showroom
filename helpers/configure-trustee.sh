#! /bin/bash
set -e

TRUSTEE_ENV=${TRUSTEE_ENV:-"gen"}

# force lowercase
TRUSTEE_ENV=$(echo "$TRUSTEE_ENV" | tr '[:upper:]' '[:lower:]')

# validate
case "$TRUSTEE_ENV" in
  rhdp|gen)
    export TRUSTEE_ENV
    ;;
  *)
    echo "ERROR: TRUSTEE_ENV must be one of: rhdp, gen (got '$TRUSTEE_ENV')" >&2
    exit 1
    ;;
esac

if ! command -v skopeo >/dev/null 2>&1; then
  echo "Please install skopeo first"
  echo "On you can install it via: sudo dnf install -y skopeo"
  exit 1
fi

# NOTE: initdata is deliberately NOT created here. It is part of the Trustee
# reference values (PCR8) and is created later by the workshop guide (see
# custom_initdata_simple.adoc).

echo "################################################"
echo "Starting the script..."
echo "If this scripts completes successfully, you will"
echo "see a final message confirming installation went"
echo "well."
echo "################################################"

echo ""

echo "################# Configuring Trustee ###############################"

mkdir -p trustee
cd trustee

# oc completion bash > oc_bash_completion
# sudo cp oc_bash_completion /etc/bash_completion.d/
# source /etc/bash_completion.d/oc_bash_completion

DOMAIN=$(oc get ingress.config/cluster -o jsonpath='{.spec.domain}')
NS=trustee-operator-system
ROUTE_NAME=kbs-route
ROUTE="${ROUTE_NAME}-${NS}.${DOMAIN}"

CN_NAME=kbs-trustee-operator-system
ORG_NAME=RedHat

oc apply -f-<<EOF
apiVersion: cert-manager.io/v1
kind: Issuer
metadata:
  name: kbs-issuer
  namespace: trustee-operator-system
spec:
  selfSigned: {}
---
apiVersion: cert-manager.io/v1
kind: Certificate
metadata:
  name: kbs-https
  namespace: trustee-operator-system
spec:
  commonName: ${CN_NAME}
  subject:
    organizations:
      - ${ORG_NAME}
  dnsNames:
    - ${ROUTE}
  privateKey:
    algorithm: RSA
    encoding: PKCS8
    size: 2048
  duration: 8760h
  renewBefore: 360h # Standard practice: renew 15 days before expiry
  secretName: trustee-tls-cert
  issuerRef:
    name: kbs-issuer
    kind: Issuer # or ClusterIssuer
---
apiVersion: cert-manager.io/v1
kind: Certificate
metadata:
  name: kbs-token
  namespace: trustee-operator-system
spec:
  dnsNames:
    - ${ROUTE}
  secretName: trustee-token-cert
  issuerRef:
    name: kbs-issuer
  privateKey:
    algorithm: ECDSA
    encoding: PKCS8
    size: 256
EOF

sleep 5
oc wait deployment cert-manager-webhook -n cert-manager --for=condition=Available=True --timeout=300s
while [[ $(oc get endpoints cert-manager-webhook -n cert-manager -o jsonpath='{.subsets[*].addresses[*].ip}') == "" ]]; do
  echo "Waiting for cert-manager-webhook endpoints..."
  sleep 5
done
oc wait certificate kbs-https -n trustee-operator-system --for=condition=Ready --timeout=60s
oc wait certificate kbs-token -n trustee-operator-system --for=condition=Ready --timeout=60s
oc get secrets -n trustee-operator-system | grep /tls || true
####################################################################
echo "################################################"

oc apply -f-<<EOF
apiVersion: confidentialcontainers.org/v1alpha1
kind: TrusteeConfig
metadata:
  name: trusteeconfig
  namespace: trustee-operator-system
spec:
  profileType: Restricted
  kbsServiceType: ClusterIP
  httpsSpec:
    tlsSecretName: trustee-tls-cert
  attestationTokenVerificationSpec:
    tlsSecretName: trustee-token-cert
EOF

sleep 2
oc get secrets -n trustee-operator-system | grep trusteeconfig || true
oc get configmaps -n trustee-operator-system | grep trusteeconfig || true

echo "################################################"

TRUSTEE_CERT=$(oc get secret trustee-tls-cert -n trustee-operator-system -o json | jq -r '.data."tls.crt"' | base64 --decode)

TRUSTEE_HOST="https://$(oc get route -n trustee-operator-system kbs-route \
  -o jsonpath={.spec.host})"

echo $TRUSTEE_HOST

echo "################################################"

curl -L https://raw.githubusercontent.com/confidential-devhub/workshop-on-ARO-showroom/refs/heads/showroom/helpers/cosign.pub -o cosign.pub

SIGNATURE_SECRET_NAME=conf-devhub-signature
SIGNATURE_SECRET_FILE=pub-key

oc create secret generic $SIGNATURE_SECRET_NAME \
    --from-file=$SIGNATURE_SECRET_FILE=./cosign.pub \
    -n trustee-operator-system \
    --dry-run=client -o yaml | oc apply -f-

curl -L https://security.access.redhat.com/data/63405576.txt -o redhat-cosign-pub-key.pem

RH_SIGNATURE_SECRET_NAME=redhat-signature
RH_SIGNATURE_SECRET_FILE=pub-key

oc create secret generic $RH_SIGNATURE_SECRET_NAME \
    --from-file=$RH_SIGNATURE_SECRET_FILE=./redhat-cosign-pub-key.pem \
    -n trustee-operator-system \
    --dry-run=client -o yaml | oc apply -f-

SECURITY_POLICY_IMAGE=quay.io/confidential-devhub/signed
RH_SECURITY_POLICY_IMAGE=registry.access.redhat.com
RH_SECURITY_POLICY_IMAGE2=registry.redhat.io

cat > verification-policy.json <<EOF
{
  "default": [
      {
      "type": "reject"
      }
  ],
  "transports": {
      "docker": {
          "$SECURITY_POLICY_IMAGE":
          [
              {
                  "type": "sigstoreSigned",
                  "keyPath": "kbs:///default/$SIGNATURE_SECRET_NAME/$SIGNATURE_SECRET_FILE"
              }
          ],
          "$RH_SECURITY_POLICY_IMAGE":
          [
              {
                  "type": "sigstoreSigned",
                  "keyPath": "kbs:///default/$RH_SIGNATURE_SECRET_NAME/$RH_SIGNATURE_SECRET_FILE"
              }
          ],
          "$RH_SECURITY_POLICY_IMAGE2":
          [
              {
                  "type": "sigstoreSigned",
                  "keyPath": "kbs:///default/$RH_SIGNATURE_SECRET_NAME/$RH_SIGNATURE_SECRET_FILE"
              }
          ]
      }
  }
}
EOF

POLICY_SECRET_NAME=trustee-image-policy
POLICY_SECRET_FILE=policy

oc create secret generic $POLICY_SECRET_NAME \
  --from-file=$POLICY_SECRET_FILE=./verification-policy.json \
  -n trustee-operator-system \
  --dry-run=client -o yaml | oc apply -f-

####################################################################
echo "################################################"

# Download the pull secret from openshift
oc get -n openshift-config secret/pull-secret -o json \
| jq -r '.data.".dockerconfigjson"' \
| base64 -d \
| jq '.' > cluster-pull-secret.json

PODDIR=podvm
PROOTF=""

if [[ $TRUSTEE_ENV == "rhdp" ]]; then
  # The bastion home LV is only 960MB, too small for the coco-tools image.
  # /var/lib/coco-podman lives on the dedicated 10GB /var LV and is created
  # (owned by the student) during provisioning.
  PODDIR="/var/lib/coco-podman"
  PROOTF="--root $PODDIR"
else
  mkdir -p $PODDIR
fi

COCO_TOOLS_IMAGE=quay.io/openshift_sandboxed_containers/coco-tools:0.5.2
MAX_RETRIES=5
for attempt in $(seq 1 $MAX_RETRIES); do
  echo "Pulling $COCO_TOOLS_IMAGE (attempt $attempt/$MAX_RETRIES)..."
  if podman pull $PROOTF $COCO_TOOLS_IMAGE; then
    break
  fi
  if [[ $attempt -eq $MAX_RETRIES ]]; then
    echo "ERROR: Failed to pull $COCO_TOOLS_IMAGE after $MAX_RETRIES attempts" >&2
    exit 1
  fi
  sleep 5
done

podman run \
  $PROOTF  \
  --security-opt label=disable \
  -v $PODDIR:/workdir:Z \
  -w /workdir \
  -v ./cluster-pull-secret.json:/pull-secret.json:Z \
  -e REGISTRY_AUTH_FILE=/pull-secret.json \
  $COCO_TOOLS_IMAGE \
    veritas \
    --platform azure \
    --tee snp \
    --authfile /pull-secret.json \
    --skip-tlog

cat $PODDIR/rvps-reference-values.yaml
oc apply -f $PODDIR/rvps-reference-values.yaml

EXISTING_SECRETS=$(oc get kbsconfig trusteeconfig-kbs-config -n trustee-operator-system -o json \
  | jq -r '.spec.kbsSecretResources // [] | .[]')

PATCH_OPS="["
NEED_PATCH=false
for secret in "$SIGNATURE_SECRET_NAME" "$RH_SIGNATURE_SECRET_NAME" "$POLICY_SECRET_NAME"; do
  if ! echo "$EXISTING_SECRETS" | grep -qxF "$secret"; then
    [[ "$NEED_PATCH" == "true" ]] && PATCH_OPS+=","
    PATCH_OPS+="{\"op\": \"add\", \"path\": \"/spec/kbsSecretResources/-\", \"value\": \"$secret\"}"
    NEED_PATCH=true
  fi
done
PATCH_OPS+="]"

if [[ "$NEED_PATCH" == "true" ]]; then
  oc patch kbsconfig trusteeconfig-kbs-config \
    -n trustee-operator-system \
    --type=json \
    -p="$PATCH_OPS"
else
  echo "kbsSecretResources already up to date, skipping patch"
fi

echo "Updated Kbsconfig - kbsSecretResources:"
oc get kbsconfig trusteeconfig-kbs-config -n trustee-operator-system -o json \
  | jq '.spec.kbsSecretResources'

oc rollout restart deployment/trustee-deployment -n trustee-operator-system

# if [[ $TRUSTEE_ENV == "rhdp" ]]; then
# fi

echo ""
echo "################################################"
echo "Trustee configured successfully!"
echo "################################################"