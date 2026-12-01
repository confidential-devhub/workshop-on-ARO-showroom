= Custom initdata

pass:[<span style="color: red;"><b>PERSONA:</b></span>] Application developer & Operational security expert

NOTE: Remember to use the `Devel` (xref:index.adoc#panels[second tab]) user to perform developer steps, and the `opsec` (xref:index.adoc#panels[first tab]) user to perform the operational security expert steps!

Having such restrictive policy where one cannot see logs nor execute is secure, but it's a bit inconvinient in some use cases. Especially in this lab, as we don't know if the application actually ran.

But not only this lab use case. Suppose the developer wants to be able to debug or check some informations in a running CoCo pod. With the default restrictive policy, any exec command will be forbidden. On the other side, relaxing to allow exec is also not recommended, as it would allow anyone with cluster/namespace access to enter the pod and inspect data.

The solution is to use a custom policy that only allows specific commands. Such policy is defined in a specific specification called **initdata**.

[#trustee-initdata]
== The initdata policy

pass:[<span style="color: red;"><b>PERSONA:</b></span>] Operational security expert

The initdata specification provides a flexible way to initialize a CoCo peer pod with sensitive or workload-specific data at runtime, avoiding the need to embed such data in the CVM image. This enhances security by reducing exposure of confidential information and improves flexibility by eliminating custom image builds. For example, initdata can configure the Trustee URL and https certificate, the image signature policy to use, and much more.

We can apply an initdata configuration by using one of the following methods:

* Globally by including it in the OSC peer pods config map, setting a cluster-wide default for all pods. This only works in the cloud.
* For a specific pod via annotation, allowing customization for individual workloads.
+
The `io.katacontainers.config.hypervisor.cc_init_data` annotation under `metadata:annotations:` in the pod yaml spec overrides the global `INITDATA` setting in the OSC peer pods config map for that specific pod. The Kata runtime handles this precedence automatically at pod creation time.

=== A note on attestation

The initdata policy is something that is actually added in the confidential container (as annotation). However, because a confidential container is running on an untrusted environment, one cannot trust that it will be correctly inserted. Therefore, also initdata is part of the attestation measurements, so that if an attacker compromises it, Trustee will detect it and will refuse attestation.

How does attestation work?

In an attestation scenario, the client (CoCo) collects measurements from the running software, the Trusted Execution Environment (TEE) hardware and firmware and it submits a quote with the claims to the Attestation Server (Trustee). These measurements must match the trusted digests registered to the Trustee (commonly referred as reference values). This process ensures that the confidential VM (CVM) is running the expected software stack and has not been tampered with. By setting reference values, the user effectively defines the trusted digest (expected values) that Trustee expects from a valid client.

We can configure reference values for the Reference Value Provider Service (RVPS) by specifying the trusted digests of your hardware platform.

Red Hat currently ships an official CoCo podVM image (Confidential VM disk pre-installed and configured with CoCo components)  together with its measurements. Therefore the operational security persona simply needs to insert the values into the Trustee `rvps-configmap.yaml`. Such values ensure that CoCo is running that specific image, with a RH kernel and specific features like initdata policy enabled.

We also developed a tool that is able to automatically pull the RH artifact (podVM image), verify that it's signed by RH, and extract the reference values: it's called https://github.com/confidential-devhub/veritas[veritas]. Works also for bare metal.

Let's look at what we have in trustee:

NOTE: Remember to use the `Opsec` (xref:index.adoc#panels[first tab]) user to perform these steps!

[source,sh,role=execute]
----
oc extract configmap/trusteeconfig-rvps-reference-values -n trustee-operator-system --to=- | jq 'map_values(@base64d | fromjson)'
----

Expected output:

[source,texinfo,subs="attributes"]
----
# reference_value
{
  "snp_pcr03": {
    "name": "snp_pcr03",
    "expiration": "2099-12-31T00:00:00Z",
    "value": [
      "3d458cfe55cc03ea1f443f1562beec8df51c75e14a9fcf9a7234a13f198e7969"
    ]
  },
  "snp_pcr09": {
    "name": "snp_pcr09",
    "expiration": "2099-12-31T00:00:00Z",
    "value": [
      "d1cae3deb8d851ef5b84e12e062a01a8477accaf9f56b8f5fce3712277f8259b"
    ]
  },
  "snp_pcr11": {
    "name": "snp_pcr11",
    "expiration": "2099-12-31T00:00:00Z",
    "value": [
      "e452cb69e06aeeaf1f739b2145580a384a470e11c1ee144bbbda26cbbeb2cfda"
    ]
  },
  "snp_pcr12": {
    "name": "snp_pcr12",
    "expiration": "2099-12-31T00:00:00Z",
    "value": [
      "0c59201eb7c2dbd84a2870304a62373e66f6aec93d549f4b0708ae5a6f49eed3"
    ]
  }
}
----

On the cloud, we use PCRs since the measurements are done by the TPM. Each measures something else - kernel, command line, etc.

As we will see, we need to add the initdata as PCR8 in the reference values.

[#trustee-ip]
=== Create an initdata policy

In this section, we will create an the initdata to replace the default one that is shipped in the OSC operator configmap, which is minmal and just disables everything.

In this policy, we will set the Trustee address in the internal CVM components.

NOTE: Remember to use the `Opsec` (xref:index.adoc#panels[first tab]) user to perform these steps!

[source,sh,role=execute]
----
TRUSTEE_HOST="https://$(oc get route -n trustee-operator-system kbs-route \
  -o jsonpath={.spec.host})"

TRUSTEE_CERT=$(oc get secret trustee-tls-cert -n trustee-operator-system -o json | jq -r '.data."tls.crt"' | base64 --decode)

cat > initdata.toml <<EOF
algorithm = "sha256"
version = "0.1.0"

[data]
"aa.toml" = '''
[token_configs]
[token_configs.coco_as]
url = "${TRUSTEE_HOST}"

[token_configs.kbs]
url = "${TRUSTEE_HOST}"
cert = """
${TRUSTEE_CERT}
"""
'''

"cdh.toml"  = '''
socket = 'unix:///run/confidential-containers/cdh.sock'
credentials = []

[kbc]
name = "cc_kbc"
url = "${TRUSTEE_HOST}"
kbs_cert = """
${TRUSTEE_CERT}
"""

'''

"policy.rego" = '''
package agent_policy

import future.keywords.in
import future.keywords.if

default AddARPNeighborsRequest := true
default AddSwapRequest := true
default CloseStdinRequest := true
default CopyFileRequest := true
default CreateContainerRequest := true
default CreateSandboxRequest := true
default DestroySandboxRequest := true
default GetMetricsRequest := true
default GetOOMEventRequest := true
default GuestDetailsRequest := true
default ListInterfacesRequest := true
default ListRoutesRequest := true
default MemHotplugByProbeRequest := true
default OnlineCPUMemRequest := true
default PauseContainerRequest := true
default PullImageRequest := true
default RemoveContainerRequest := true
default RemoveStaleVirtiofsShareMountsRequest := true
default ReseedRandomDevRequest := true
default ResumeContainerRequest := true
default SetGuestDateTimeRequest := true
default SetPolicyRequest := false
default SignalProcessRequest := true
default StartContainerRequest := true
default StartTracingRequest := true
default StatsContainerRequest := true
default StopTracingRequest := true
default TtyWinResizeRequest := true
default UpdateContainerRequest := true
default UpdateEphemeralMountsRequest := true
default UpdateInterfaceRequest := true
default UpdateRoutesRequest := true
default WaitProcessRequest := true
default WriteStreamRequest := false

# Enable logs, to see the output of curl
default ReadStreamRequest := true

# Disable exec
default ExecProcessRequest := false

ExecProcessRequest if {
    input_command = concat(" ", input.process.Args)
    some allowed_command in policy_data.allowed_commands
    input_command == allowed_command
}

# Add allowed commands for exec
policy_data := {
  "allowed_commands": [
        "curl -s http://127.0.0.1:8006/cdh/resource/default/attestation-status/status",
        "uname -r"
  ]
}
'''
EOF

echo ""
cat initdata.toml
echo ""
----

What this initdata does is:

* Set the Trustee URL and certificate, so the CoCo guest components know where to perform attestation
* Set the `policy.rego` file, to point which kata API call the container is allowed to perform. These involve esposing logs and restrict/block exec.


In order to securely allow the user to manually perform some commands, we restrict the `exec` commands to only allow the secret fetching, and nothing else. `allowed_commands` defines the only commands allowed to be exec'ed into the CoCo pod.

What the above means is that the defined commands to `curl attestation-status/status` and `uname -r` will work, but **any** other command will fail. Even `oc exec -it pods/your_pod -- curl http://127.0.0.1:8006/cdh/resource/default/attestation-status/status2` will not work.

[IMPORTANT]
====
In general, using custom initdata is the preferred and safer way to define initdata, rather than having a generic single policy for all pods. In this workshop are using a generic one to simplify the user experience.
====

[#trustee-pr]
=== A note on `policy.rego`

Under `policy.rego`, you can specify a custom Kata Agent policy. The default policy allows all API calls. For production environments, set `ReadStreamRequest` and `ExecProcessRequest` to `false` to disable the `oc exec` and `oc log` APIs, preventing unencrypted data transmission via the control plane. Adjust other `true` or `false` values to customize the policy further based on your needs. Note that if `ExecProcessRequest` is enabled, but `ReadStreamRequest` is not, the user can still inject commands, but won't be able to see the output. **This does not mean the command won't be executed**.

For more information about the possible initdata policy please check https://github.com/kata-containers/kata-containers/blob/main/docs/how-to/how-to-use-the-kata-agent-policy.md#encode-a-policy-file[alternative Kata policy, window=blank].

=== Measure the policy

Let's convert the policy in base64 and store it in the `INITDATA` variable.

[source,sh,role=execute]
----
INITDATA=$(cat initdata.toml | gzip | base64 -w0)
echo ""
echo $INITDATA
----

[#pcr8]
Now, let's calculate the expected value of PCR8, which will be given in the reference values to make sure that every CoCo pod actually uses this initdata config.

[source,sh,role=execute]
----
initial_pcr=0000000000000000000000000000000000000000000000000000000000000000
hash=$(sha256sum initdata.toml | cut -d' ' -f1)
PCR8_HASH=$(echo -n "$initial_pcr$hash" | xxd -r -p | sha256sum | cut -d' ' -f1)
echo ""
echo "PCR 8:" $PCR8_HASH
----

== Update the reference values

As we have a new initdata, we need to tell the Trustee that it can also accept such.

In order to do so, all we need to do is to add the new PCR8 to the reference values:

[source,sh,role=execute]
----
oc get configmap trusteeconfig-rvps-reference-values \
  -n trustee-operator-system -o json \
| jq --arg p1 "$PCR8_HASH" '
  .data.reference_value |= (
    fromjson
    | with_entries(
        if (.key | test("^(snp|tdx)_pcr08$"))
        then .value |= (
          @base64d | fromjson
          | .value += [$p1]
          | tojson | @base64
        )
        else .
        end
      )
    | tojson
  )
  | del(.metadata.resourceVersion)
' \
| oc replace -f -

echo ""

oc get configmap trusteeconfig-rvps-reference-values \
  -n trustee-operator-system \
  -o jsonpath='{.data.reference_value}' \
| jq 'map_values(@base64d | fromjson)'
----

The PCR8 should be added to the `snp_pcr08` list.

And finally let's apply the changes.

[source,sh,role=execute]
----
oc rollout restart deployment/trustee-deployment -n trustee-operator-system
----

== Run the application

pass:[<span style="color: red;"><b>PERSONA:</b></span>] Application developer

NOTE: Remember to use the `Devel` (xref:index.adoc#panels[second tab]) user to perform these steps!

Once that Trustee is updated, we can inject our custom initdata and see the pod running with a slightly relaxed but still secure policy.

To keep things as simple as possible, we will use the xref:simple_pod.adoc[CoCo pod with default settings] example.

[source,sh,role=execute]
----
# simulate Opsec -> developer handover of initdata
CUSTOM_INITDATA_B64=$(cat ~/opsec/initdata.toml | gzip | base64 -w0)
----

[source,sh,role=execute]
----
cat > relaxed-fd.yaml << EOF
apiVersion: v1
kind: Pod
metadata:
  name: initdata-fraud-detection
  namespace: default
  annotations:
    io.katacontainers.config.hypervisor.cc_init_data: "$CUSTOM_INITDATA_B64"
spec:
  runtimeClassName: kata-remote
  containers:
    - name: fraud-detection
      image: quay.io/confidential-devhub/signed/fraud-detection:latest
      securityContext:
        privileged: false
        allowPrivilegeEscalation: false
        runAsNonRoot: true
        runAsUser: 1001
        capabilities:
          drop:
            - ALL
        seccompProfile:
          type: RuntimeDefault
EOF

echo ""
cat relaxed-fd.yaml
echo ""
----

Note how the only difference in the podspec from the original example is the addition of `metadata:annotations:io.katacontainers.config.hypervisor.cc_init_data`.

Let's run the pod.

[source,sh,role=execute]
----
oc apply -f relaxed-fd.yaml
----

Wait that the pod is created.

[source,sh,role=execute]
----
watch oc get pods/initdata-fraud-detection -n default
----

The pod is ready when the `STATUS` is in `Running`.

== Verify that is possible to exec

Once the pod is ready, let's try to exec into it.

Check that pod exec is disabled

[source,sh,role=execute]
----
oc exec -it pods/initdata-fraud-detection -n default -- bash
----

And notice how an error is returned:

[source,texinfo,subs="attributes"]
----
error: Internal error occurred: error executing command in container: cannot enter container ba883405d94b151886307518daa04171716edcb410e8b4ff556a76ca951fbfa9, with err rpc error: code = PermissionDenied desc = "ExecProcessRequest is blocked by policy: ": unknown
----

Since this is one of the only commands allowed, let's try to `exec` to get the example Trustee secret `attestation-status/status` into the pod.

[source,sh,role=execute]
----
oc exec -it pods/initdata-fraud-detection -n default -- curl -s http://127.0.0.1:8006/cdh/resource/default/attestation-status/status && echo ""
----

And as expected, the secret is returned successfully.

[source,texinfo,subs="attributes"]
----
[azure@bastion ~]# oc exec -it pods/initdata-fraud-detection -n default -- curl -s http://127.0.0.1:8006/cdh/resource/default/attestation-status/status && echo ""
success
----

Trying any other command in `exec` will fail.

[source,sh,role=execute]
----
oc exec -it pods/initdata-fraud-detection -n default -- ls && echo ""
----

[source,texinfo,subs="attributes"]
----
[azure@bastion ~]# oc exec -it pods/initdata-fraud-detection -n default -- ls
error: Internal error occurred: error executing command in container: cannot enter container ba883405d94b151886307518daa04171716edcb410e8b4ff556a76ca951fbfa9, with err rpc error: code = PermissionDenied desc = "ExecProcessRequest is blocked by policy: ": unknown
----

[#destroy]
== Destroy the pod

[source,sh,role=execute]
----
oc delete pods/initdata-fraud-detection -n default --wait=false
----

