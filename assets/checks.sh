# shellcheck shell=bash disable=SC2034,SC2016
COUNT=17
LIMIT_MIN=120
TITLE=([1]="Pods are not being scheduled" [2]="Node is NotReady" [3]="RBAC for a release bot" [4]="Logging sidecar" [5]="NetworkPolicy" [6]="StorageClass and dynamic volume" [7]="Unreachable Service" [8]="Helm" [9]="CustomResourceDefinition" [10]="Migrate an Ingress to Gateway API" [11]="Custom DNS name in CoreDNS" [12]="Kustomize overlay" [13]="HorizontalPodAutoscaler" [14]="Priority and spreading over nodes" [15]="Volume that does not bind" [16]="Application that does not start" [17]="Join command for a new worker")
POINTS=([1]=8 [2]=8 [3]=5 [4]=5 [5]=7 [6]=5 [7]=7 [8]=5 [9]=5 [10]=7 [11]=6 [12]=5 [13]=5 [14]=5 [15]=5 [16]=7 [17]=5)

ready() { # namespace deployment count
  [ "$(k -n "$1" get deploy "$2" -o jsonpath='{.status.readyReplicas}')" = "$3" ] &&
    [ "$(k -n "$1" get deploy "$2" -o jsonpath='{.status.updatedReplicas}')" = "$3" ]
}

q1() {
  gate "kube-scheduler Pod is Running and Ready" \
    '[ "$(k -n kube-system get pod -l component=kube-scheduler -o jsonpath="{.items[0].status.containerStatuses[0].ready}")" = true ]'
  ck "Deployment compass has 2 ready Pods" 'ready pilot compass 2'
  ck "Pods were placed by the scheduler (no nodeName in the Deployment)" \
    '[ -z "$(k -n pilot get deploy compass -o jsonpath="{.spec.template.spec.nodeName}")" ] && ready pilot compass 2'
}

can() { k auth can-i "$@" --as=system:serviceaccount:harbor:release-bot; }
q3() {
  gate "ServiceAccount, Role and RoleBinding named release-bot exist" \
    'k -n harbor get sa release-bot && k -n harbor get role release-bot && k -n harbor get rolebinding release-bot'
  ck "Can get, list, watch and patch Deployments" \
    'can get deployments -n harbor && can list deployments -n harbor && can watch deployments -n harbor && can patch deployments -n harbor'
  ck "Can read Pod logs" 'can get pods --subresource=log -n harbor'
  ck "Can get only the ConfigMap release-flags" \
    'can get configmap/release-flags -n harbor && ! can get configmap/billing-flags -n harbor'
  ck "Has no extra permissions" \
    'can get deployments -n harbor && ! can delete deployments -n harbor && ! can create deployments -n harbor && ! can get secrets -n harbor && ! can get deployments -n default'
}

q4() {
  gate "log-tailer is a native sidecar (init container that always restarts)" \
    '[ "$(k -n ledger get deploy ledger -o jsonpath="{.spec.template.spec.initContainers[?(@.name==\"log-tailer\")].restartPolicy}")" = Always ]'
  ck "Both containers share an emptyDir volume at /var/log/ledger" \
    'k -n ledger get deploy ledger -o json | jq -e ".spec.template.spec as \$s | (\$s.containers[]|select(.name==\"app\").volumeMounts[]|select(.mountPath|rtrimstr(\"/\")==\"/var/log/ledger\").name) as \$a | (\$s.initContainers[]|select(.name==\"log-tailer\").volumeMounts[]|select(.mountPath|rtrimstr(\"/\")==\"/var/log/ledger\").name) as \$b | \$a==\$b and ([\$s.volumes[]|select(.name==\$a and has(\"emptyDir\"))]|length==1)"'
  ck "Deployment ledger is ready" 'ready ledger ledger 1'
  ck "Application log is visible in the log-tailer output" \
    'k -n ledger logs deploy/ledger -c log-tailer --tail=20 | grep -q "ledger entry"'
}

ip() { k -n "$1" get pod -l "app=$2" -o jsonpath='{.items[0].status.podIP}'; }
get() { k -n "$1" exec "deploy/$2" -- wget -qO- -T 2 "http://$3"; }
q5() {
  gate "NetworkPolicy api-guard exists in Namespace bank" 'k -n bank get netpol api-guard'
  ck "web reaches api on port 8080" 'get bank web "$(ip bank api):8080"'
  ck "Namespace partner reaches api on port 8080" 'get partner client "$(ip bank api):8080"'
  ck "rogue cannot reach api" 'get bank web "$(ip bank api):8080" && ! get bank rogue "$(ip bank api):8080"'
  ck "web cannot reach api on port 9090" 'get bank web "$(ip bank api):8080" && ! get bank web "$(ip bank api):9090"'
  ck "api reaches db on port 5432, but not rogue" \
    'get bank api "$(ip bank db):5432" && ! get bank api "$(ip bank rogue):8080"'
  ck "api can still resolve DNS names" \
    'k -n bank exec deploy/api -- timeout 6 nslookup db.bank.svc.cluster.local && k -n bank get netpol api-guard -o json | jq -e ".spec.policyTypes|index(\"Egress\")"'
}

q6() {
  gate "StorageClass archive has the requested settings" \
    '[ "$(k get sc archive -o jsonpath="{.provisioner} {.reclaimPolicy} {.volumeBindingMode}")" = "rancher.io/local-path Retain WaitForFirstConsumer" ]'
  ck "archive is not a default StorageClass" \
    '[ "$(k get sc archive -o json | jq -r ".metadata.annotations[\"storageclass.kubernetes.io/is-default-class\"] // \"false\"")" != true ]'
  ck "PVC archive-data is Bound, 200Mi, class archive" \
    '[ "$(k -n vault get pvc archive-data -o jsonpath="{.status.phase} {.spec.resources.requests.storage} {.spec.storageClassName}")" = "Bound 200Mi archive" ]'
  ck "Pod archiver uses the PVC and wrote /archive/ready" \
    '[ "$(k -n vault get pod archiver -o json | jq -r "[.spec.volumes[].persistentVolumeClaim.claimName // empty]|join(\",\")")" = archive-data ] && k -n vault exec archiver -- grep -q ok /archive/ready'
}

q7() {
  gate "Deployment tracker has 2 ready Pods" 'ready orbit tracker 2'
  ck "The readiness probe still exists and checks /ready" \
    '[ "$(k -n orbit get deploy tracker -o jsonpath="{.spec.template.spec.containers[0].readinessProbe.httpGet.path}")" = /ready ]'
  ck "Service tracker has 2 endpoints" \
    '[ "$(k -n orbit get endpointslice -l kubernetes.io/service-name=tracker -o json | jq "[.items[].endpoints[]?|select(.conditions.ready)]|length")" = 2 ]'
  ck "Service tracker answers on port 80" \
    'k -n orbit exec deploy/tracker -- wget -qO- -T 3 http://tracker.orbit.svc.cluster.local:80/ | grep -q "tracker online"'
}

q8() {
  ck "Release beacon was rolled back and its Deployment is ready" \
    'helm -n signals history beacon -o json | jq -e "length>=3 and (.[-1].description|test(\"Rollback to 1\"))" && ready signals beacon 1'
  ck "Release beacon-eu is deployed in signals-eu with 2 ready Pods" \
    'helm -n signals-eu status beacon-eu -o json | jq -e ".info.status==\"deployed\"" && ready signals-eu beacon-eu 2'
  ck "Release beacon-eu uses the message hello-eu" \
    'helm -n signals-eu get values beacon-eu -o json | jq -e ".message==\"hello-eu\""'
  ck "render.yaml holds the rendered chart with 5 replicas, not installed" \
    'grep -qE "^ +replicas: 5" /root/answers/8/render.yaml && grep -q "kind: Deployment" /root/answers/8/render.yaml && ! k get deploy -A | grep -q beacon-test'
}

q9() {
  gate "CRD backupplans.ops.example.io is established" \
    'k get crd backupplans.ops.example.io -o json | jq -e ".status.conditions[]|select(.type==\"Established\").status==\"True\""'
  ck "BackupPlan nightly has the requested spec" \
    'k -n ops-tools get backupplans.ops.example.io nightly -o json | jq -e ".spec.schedule==\"0 1 * * *\" and .spec.retentionDays==14 and .spec.target==\"etcd\""'
  ck "Documentation of spec.retentionDays saved" 'grep -qi "How many days" /root/answers/9/retention.txt'
  ck "ClusterRole backupplan-viewer is aggregated into view" \
    'k get clusterrole view -o json | jq -e "[.rules[]|select((.resources//[])|index(\"backupplans\"))|.verbs[]]|unique==[\"get\",\"list\",\"watch\"]" && k get clusterrole backupplan-viewer'
}

j() { jq -e "$1"; }

q2() {
  gate "node01 is Ready" \
    '[ "$(k get node node01 -o jsonpath="{.status.conditions[?(@.type==\"Ready\")].status}")" = True ]'
  ck "kubelet on node01 is running" '[ "$(sshn systemctl is-active kubelet)" = active ]'
  ck "kubelet on node01 starts after a reboot" '[ "$(sshn systemctl is-enabled kubelet)" = enabled ]'
  ck "node01 accepts Pods (not cordoned)" '[ "$(k get node node01 -o jsonpath="{.spec.unschedulable}")" != true ]'
}

q10() {
  gate "Gateway shop-gw exists with GatewayClass mock-gateway" \
    '[ "$(k -n shop get gateways.gateway.networking.k8s.io shop-gw -o jsonpath="{.spec.gatewayClassName}")" = mock-gateway ]'
  ck "HTTPS listener on 443 terminates TLS with Secret shop-tls" \
    'k -n shop get gateways.gateway.networking.k8s.io shop-gw -o json | j ".spec.listeners|any(.port==443 and .protocol==\"HTTPS\" and .hostname==\"shop.example.local\" and .tls.mode==\"Terminate\" and .tls.certificateRefs[0].name==\"shop-tls\")"'
  gate "HTTPRoute shop-route is attached to shop-gw for shop.example.local" \
    'k -n shop get httproutes.gateway.networking.k8s.io shop-route -o json | j "(.spec.parentRefs|any(.name==\"shop-gw\")) and (.spec.hostnames==[\"shop.example.local\"])"'
  ck "/ goes to storefront and /cart goes to cart" \
    'k -n shop get httproutes.gateway.networking.k8s.io shop-route -o json | j "[.spec.rules[] as \$r|\$r.matches[]|select((.headers//[])==[])|{p:.path.value,t:.path.type,b:\$r.backendRefs[0].name,o:\$r.backendRefs[0].port}] as \$m|(\$m|any(.p==\"/\" and .t==\"PathPrefix\" and .b==\"storefront\" and .o==80)) and (\$m|any(.p==\"/cart\" and .t==\"PathPrefix\" and .b==\"cart\" and .o==80))"'
  ck "/cart with header X-Canary: true goes to cart-v2" \
    'k -n shop get httproutes.gateway.networking.k8s.io shop-route -o json | j "[.spec.rules[] as \$r|\$r.matches[]|select(.path.value==\"/cart\" and ((.headers//[])|any((.name|ascii_downcase)==\"x-canary\" and .value==\"true\")))|\$r.backendRefs[0].name]==[\"cart-v2\"]"'
  ck "The old Ingress was removed" '[ -z "$(k -n shop get ingress -o name)" ] && k get ns shop'
}

dns() { k -n data exec deploy/dnscheck -- timeout 8 nslookup "$1"; }
q11() {
  ck "Backup of the original ConfigMap saved" \
    'grep -q "kind: ConfigMap" /root/answers/11/coredns-backup.yaml && grep -q "cluster.local" /root/answers/11/coredns-backup.yaml && ! grep -q legacy-db /root/answers/11/coredns-backup.yaml'
  gate "legacy-db.corp.internal resolves to Service postgres" \
    'dns legacy-db.corp.internal. | grep -qw "$(k -n data get svc postgres -o jsonpath="{.spec.clusterIP}")"'
  ck "Normal cluster names still resolve" 'dns kubernetes.default.svc.cluster.local.'
  ck "All CoreDNS Pods are ready" \
    'k -n kube-system get deploy coredns -o json | j ".status.readyReplicas==.spec.replicas and .status.updatedReplicas==.spec.replicas"'
}

q12() {
  local d=/root/kustomize/overlays/staging
  gate "The overlay builds" "k kustomize $d"
  ck "The base directory was not changed" \
    '[ "$(cat /root/kustomize/base/* | sha256sum)" = "$(cat "$DIR/base.sha")" ]'
  ck "Deployment staging-pulse runs 3 ready Pods with busybox:1.37" \
    'ready pulse-staging staging-pulse 3 && [ "$(k -n pulse-staging get deploy staging-pulse -o jsonpath="{.spec.template.spec.containers[0].image}")" = busybox:1.37 ]'
  ck "Service staging-pulse exists" 'k -n pulse-staging get svc staging-pulse'
  ck "LOG_LEVEL=debug comes from a generated ConfigMap" \
    '[ "$(k -n pulse-staging exec deploy/staging-pulse -- printenv LOG_LEVEL)" = debug ] && k kustomize '"$d"' | grep -qE "name: staging-pulse-config-[a-z0-9]+"'
}

q13() {
  gate "HPA checkout targets Deployment checkout" \
    'k -n rush get hpa checkout -o json | j ".spec.scaleTargetRef.kind==\"Deployment\" and .spec.scaleTargetRef.name==\"checkout\""'
  ck "Between 2 and 6 replicas" 'k -n rush get hpa checkout -o json | j ".spec.minReplicas==2 and .spec.maxReplicas==6"'
  ck "Average CPU utilization target is 65%" \
    'k -n rush get hpa checkout -o json | j ".spec.metrics|any(.resource.name==\"cpu\" and .resource.target.averageUtilization==65)"'
  ck "Scale-down stabilization window is 120 seconds" \
    'k -n rush get hpa checkout -o json | j ".spec.behavior.scaleDown.stabilizationWindowSeconds==120"'
  ck "Container requests 50m CPU" \
    '[ "$(k -n rush get deploy checkout -o jsonpath="{.spec.template.spec.containers[0].resources.requests.cpu}")" = 50m ]'
}

q14() {
  gate "PriorityClass mesh-critical has value 500000 and is not the default" \
    'k get priorityclass mesh-critical -o json | j ".value==500000 and (.globalDefault//false)==false"'
  ck "Deployment relay uses the PriorityClass" \
    '[ "$(k -n mesh get deploy relay -o jsonpath="{.spec.template.spec.priorityClassName}")" = mesh-critical ]'
  ck "Two Pods on one node are forbidden by a hard rule" \
    'k -n mesh get deploy relay -o json | j ".spec.template.spec|((.affinity.podAntiAffinity.requiredDuringSchedulingIgnoredDuringExecution//[])|any(.topologyKey==\"kubernetes.io/hostname\")) or ((.topologySpreadConstraints//[])|any(.topologyKey==\"kubernetes.io/hostname\" and .maxSkew==1 and .whenUnsatisfiable==\"DoNotSchedule\"))"'
  ck "relay runs on both nodes" \
    'ready mesh relay 2 && [ "$(k -n mesh get pod -l app=relay --field-selector=status.phase=Running -o jsonpath="{range .items[*]}{.spec.nodeName}{\"\n\"}{end}" | sort -u | wc -l)" = 2 ]'
}

q15() {
  gate "PVC media-pvc is Bound to PV media-pv" \
    '[ "$(k -n media get pvc media-pvc -o jsonpath="{.status.phase} {.spec.volumeName}")" = "Bound media-pv" ]'
  ck "PV media-pv was not deleted and recreated" \
    '[ "$(k get pv media-pv -o jsonpath="{.metadata.uid}")" = "$(cat "$DIR/media-pv.uid")" ]'
  ck "Deployment player is ready and mounts media-pvc" \
    'ready media player 1 && [ "$(k -n media get deploy player -o jsonpath="{.spec.template.spec.volumes[0].persistentVolumeClaim.claimName}")" = media-pvc ]'
}

q16() {
  gate "Deployment drill is ready" 'ready quarry drill 1'
  ck "DRILL_MODE is read from ConfigMap drill-config" \
    '[ "$(k -n quarry exec deploy/drill -- printenv DRILL_MODE)" = deep ] && [ "$(k -n quarry get deploy drill -o jsonpath="{.spec.template.spec.containers[0].env[?(@.name==\"DRILL_MODE\")].valueFrom.configMapKeyRef.name}")" = drill-config ]'
  ck "The certificate is mounted from Secret drill-certs" \
    'k -n quarry exec deploy/drill -- test -s /certs/tls.crt && [ "$(k -n quarry get deploy drill -o jsonpath="{.spec.template.spec.volumes[0].secret.secretName}")" = drill-certs ]'
  ck "The liveness probe still exists and checks the right port" \
    '[ "$(k -n quarry get deploy drill -o jsonpath="{.spec.template.spec.containers[0].livenessProbe.httpGet.port}")" = 8080 ]'
  ck "ConfigMap and Secret were not changed" \
    '[ "$(k -n quarry get cm/drill-config secret/drill-certs -o json | jq -cS "[.items[].data]" | sha256sum)" = "$(cat "$DIR/quarry.sha")" ]'
}

q17() {
  local f=/root/answers/17/join.sh t id
  t=$(grep -oE '[a-z0-9]{6}\.[a-z0-9]{16}' "$f" 2>/dev/null | head -1); id=${t%%.*}
  gate "join.sh holds a kubeadm join command" "grep -q 'kubeadm join' $f && [ -n '$t' ]"
  gate "The token exists and is described as worker-03" \
    '[ "$(k -n kube-system get secret "bootstrap-token-'"$id"'" -o jsonpath="{.data.description}" | base64 -d)" = worker-03 ]'
  ck "The token is valid for 3 hours at most" \
    'e=$(date -d "$(k -n kube-system get secret "bootstrap-token-'"$id"'" -o jsonpath="{.data.expiration}" | base64 -d)" +%s) && l=$((e - $(date +%s))) && [ $l -gt 0 ] && [ $l -le 10800 ]'
  ck "The CA certificate hash is correct" \
    'h=$(openssl x509 -pubkey -noout -in /etc/kubernetes/pki/ca.crt | openssl pkey -pubin -outform der | sha256sum | cut -d" " -f1) && [ ${#h} = 64 ] && grep -q "sha256:$h" /root/answers/17/join.sh'
}
