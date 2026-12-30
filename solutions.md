# Score and solutions

Finished? Grade your work before you open a solution:

`exam score`{{exec}}

Then fix what failed, and check single questions again with `exam check <number>`.

<details><summary>Q1 | Pods are not being scheduled</summary>

Pods stay `Pending` with no events, so look at the scheduler:

```bash
kubectl -n pilot describe pod | tail
kubectl -n kube-system get pods | grep scheduler
crictl ps -a | grep scheduler
crictl logs <container-id>
```

The first error is `unknown flag: --leader-elected`. Fix it in `/etc/kubernetes/manifests/kube-scheduler.yaml` and look at the logs again, because there is a second error: the kubeconfig path does not exist.

```yaml
    - --kubeconfig=/etc/kubernetes/scheduler.conf
    - --leader-elect=true
```

The kubelet restarts the static Pod by itself. If that takes long, move the file out of the directory, wait a few seconds and move it back.

</details>

<details><summary>Q2 | Node is NotReady</summary>

```bash
kubectl describe node node01 | grep -A8 Conditions
ssh node01
systemctl status kubelet
journalctl -u kubelet -n 30 --no-pager
```

The log says that the client CA file `/etc/kubernetes/pki/cluster-ca.crt` can't be loaded. `ls /etc/kubernetes/pki` shows that the file is called `ca.crt`.

```bash
vim /var/lib/kubelet/config.yaml     # clientCAFile: /etc/kubernetes/pki/ca.crt
systemctl enable --now kubelet       # it was also disabled
systemctl restart kubelet
exit
kubectl get nodes
```

</details>

<details><summary>Q3 | RBAC for a release bot</summary>

```bash
kubectl -n harbor create sa release-bot
kubectl -n harbor create role release-bot --verb=get,list,watch,patch \
  --resource=deployments.apps --dry-run=client -o yaml > role.yaml
```

Add the other two rules to `role.yaml` and apply it:

```yaml
- apiGroups: [""]
  resources: ["pods/log"]
  verbs: ["get"]
- apiGroups: [""]
  resources: ["configmaps"]
  resourceNames: ["release-flags"]
  verbs: ["get"]
```

```bash
kubectl apply -f role.yaml
kubectl -n harbor create rolebinding release-bot --role=release-bot --serviceaccount=harbor:release-bot
kubectl -n harbor auth can-i --list --as=system:serviceaccount:harbor:release-bot
```

</details>

<details><summary>Q4 | Logging sidecar</summary>

`kubectl -n ledger edit deploy ledger`, and change the Pod template:

```yaml
    spec:
      initContainers:
      - name: log-tailer
        image: busybox:1.36
        restartPolicy: Always
        command: ["sh", "-c", "tail -n +1 -F /var/log/ledger/app.log"]
        volumeMounts:
        - name: logs
          mountPath: /var/log/ledger
      containers:
      - name: app
        # keep the image and command
        volumeMounts:
        - name: logs
          mountPath: /var/log/ledger
      volumes:
      - name: logs
        emptyDir: {}
```

`restartPolicy: Always` on the init container is what makes it a sidecar. Use `tail -F`, because the file doesn't exist yet when the sidecar starts.

</details>

<details><summary>Q5 | NetworkPolicy</summary>

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: api-guard
  namespace: bank
spec:
  podSelector:
    matchLabels:
      app: api
  policyTypes: [Ingress, Egress]
  ingress:
  - from:
    - podSelector:
        matchLabels:
          app: web
    - namespaceSelector:
        matchLabels:
          team: partner
    ports:
    - protocol: TCP
      port: 8080
  egress:
  - to:
    - podSelector:
        matchLabels:
          app: db
    ports:
    - protocol: TCP
      port: 5432
  - ports:
    - protocol: UDP
      port: 53
    - protocol: TCP
      port: 53
```

The two sources are separate list items, which means OR. In one item (without the second `-`) they would mean AND.

</details>

<details><summary>Q6 | StorageClass and dynamic volume</summary>

```yaml
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: archive
provisioner: rancher.io/local-path
reclaimPolicy: Retain
volumeBindingMode: WaitForFirstConsumer
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: archive-data
  namespace: vault
spec:
  storageClassName: archive
  accessModes: [ReadWriteOnce]
  resources:
    requests:
      storage: 200Mi
---
apiVersion: v1
kind: Pod
metadata:
  name: archiver
  namespace: vault
spec:
  containers:
  - name: archiver
    image: busybox:1.36
    command: ["sh", "-c", "echo ok > /archive/ready; sleep 1d"]
    volumeMounts:
    - name: data
      mountPath: /archive
  volumes:
  - name: data
    persistentVolumeClaim:
      claimName: archive-data
```

The claim stays `Pending` until the Pod exists. That is expected with `WaitForFirstConsumer`.

</details>

<details><summary>Q7 | Unreachable Service</summary>

There are three problems:

```bash
kubectl -n orbit get pods                 # 0/1 ready
kubectl -n orbit describe pod | tail      # readiness probe: connection refused on 8081
kubectl -n orbit get endpointslices       # no endpoints
kubectl -n orbit get svc tracker -o yaml  # wrong selector and targetPort
```

1. `kubectl -n orbit edit deploy tracker`: set the readiness probe port to `8080`.
2. `kubectl -n orbit edit svc tracker`: change the selector from `traker` to `app: tracker`.
3. In the same Service, set `targetPort: 8080` and keep `port: 80`.

</details>

<details><summary>Q8 | Helm</summary>

```bash
helm -n signals history beacon
helm -n signals rollback beacon 1

helm show values /root/charts/beacon
helm -n signals-eu install beacon-eu /root/charts/beacon --create-namespace \
  --set replicaCount=2 --set message=hello-eu

helm template beacon-test /root/charts/beacon --set replicaCount=5 > /root/answers/8/render.yaml
```

</details>

<details><summary>Q9 | CustomResourceDefinition</summary>

```bash
kubectl apply -f /root/crd/backupplan-crd.yaml
kubectl explain backupplan.spec.retentionDays > /root/answers/9/retention.txt
```

```yaml
apiVersion: ops.example.io/v1
kind: BackupPlan
metadata:
  name: nightly
  namespace: ops-tools
spec:
  schedule: "0 1 * * *"
  retentionDays: 14
  target: etcd
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: backupplan-viewer
  labels:
    rbac.authorization.k8s.io/aggregate-to-view: "true"
rules:
- apiGroups: ["ops.example.io"]
  resources: ["backupplans"]
  verbs: ["get", "list", "watch"]
```

</details>

<details><summary>Q10 | Migrate an Ingress to Gateway API</summary>

```yaml
apiVersion: gateway.networking.k8s.io/v1
kind: Gateway
metadata:
  name: shop-gw
  namespace: shop
spec:
  gatewayClassName: mock-gateway
  listeners:
  - name: https
    protocol: HTTPS
    port: 443
    hostname: shop.example.local
    tls:
      mode: Terminate
      certificateRefs:
      - name: shop-tls
---
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: shop-route
  namespace: shop
spec:
  parentRefs:
  - name: shop-gw
  hostnames: [shop.example.local]
  rules:
  - matches:
    - path: {type: PathPrefix, value: /cart}
      headers:
      - name: X-Canary
        value: "true"
    backendRefs:
    - {name: cart-v2, port: 80}
  - matches:
    - path: {type: PathPrefix, value: /cart}
    backendRefs:
    - {name: cart, port: 80}
  - matches:
    - path: {type: PathPrefix, value: /}
    backendRefs:
    - {name: storefront, port: 80}
```

```bash
kubectl -n shop delete ingress shop
```

Path and header must be in the **same** match item. Two separate items would mean OR.

</details>

<details><summary>Q11 | Custom DNS name in CoreDNS</summary>

```bash
kubectl -n kube-system get cm coredns -o yaml > /root/answers/11/coredns-backup.yaml
kubectl -n kube-system edit cm coredns
```

Add one line inside the `.:53 { ... }` block, before `kubernetes`:

```
rewrite name legacy-db.corp.internal postgres.data.svc.cluster.local
```

```bash
kubectl -n kube-system rollout restart deploy coredns
kubectl -n kube-system rollout status deploy coredns
kubectl -n data exec deploy/dnscheck -- nslookup legacy-db.corp.internal
```

A `hosts` entry with the IP would break when the Service IP changes.

</details>

<details><summary>Q12 | Kustomize overlay</summary>

`/root/kustomize/overlays/staging/kustomization.yaml`:

```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
namespace: pulse-staging
namePrefix: staging-
resources:
- ../../base
replicas:
- name: pulse
  count: 3
images:
- name: busybox
  newTag: "1.37"
configMapGenerator:
- name: pulse-config
  literals:
  - LOG_LEVEL=debug
```

```bash
kubectl kustomize /root/kustomize/overlays/staging   # look at the result first
kubectl apply -k /root/kustomize/overlays/staging
```

</details>

<details><summary>Q13 | HorizontalPodAutoscaler</summary>

```bash
kubectl -n rush set resources deploy checkout --requests=cpu=50m
```

```yaml
apiVersion: autoscaling/v2
kind: HorizontalPodAutoscaler
metadata:
  name: checkout
  namespace: rush
spec:
  scaleTargetRef:
    apiVersion: apps/v1
    kind: Deployment
    name: checkout
  minReplicas: 2
  maxReplicas: 6
  metrics:
  - type: Resource
    resource:
      name: cpu
      target:
        type: Utilization
        averageUtilization: 65
  behavior:
    scaleDown:
      stabilizationWindowSeconds: 120
```

</details>

<details><summary>Q14 | Priority and spreading over nodes</summary>

```bash
kubectl create priorityclass mesh-critical --value=500000
```

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: relay
  namespace: mesh
spec:
  replicas: 2
  selector:
    matchLabels:
      app: relay
  template:
    metadata:
      labels:
        app: relay
    spec:
      priorityClassName: mesh-critical
      tolerations:
      - key: node-role.kubernetes.io/control-plane
        operator: Exists
        effect: NoSchedule
      affinity:
        podAntiAffinity:
          requiredDuringSchedulingIgnoredDuringExecution:
          - labelSelector:
              matchLabels:
                app: relay
            topologyKey: kubernetes.io/hostname
      containers:
      - name: relay
        image: busybox:1.36
        command: ["sleep", "1d"]
```

The toleration is only needed when the control plane node has the taint, but it never hurts.

</details>

<details><summary>Q15 | Volume that does not bind</summary>

Compare the claim with the volume:

```bash
kubectl get pv media-pv                          # 1Gi, RWO, class manual-media, status Released
kubectl -n media get pvc media-pvc -o yaml       # 2Gi, RWX, class manual
kubectl -n media describe pod | tail -3          # claim "media-claim" not found
```

1. The volume is `Released`, because it still points to a deleted claim. Remove that reference:

```bash
kubectl patch pv media-pv --type=json -p '[{"op":"remove","path":"/spec/claimRef"}]'
```

2. Recreate the claim (`kubectl -n media delete pvc media-pvc` first):

```yaml
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: media-pvc
  namespace: media
spec:
  storageClassName: manual-media
  accessModes: [ReadWriteOnce]
  resources:
    requests:
      storage: 1Gi
```

3. `kubectl -n media edit deploy player`: set `claimName: media-pvc`.

</details>

<details><summary>Q16 | Application that does not start</summary>

Each fix reveals the next problem, so run `kubectl -n quarry describe pod` after each one:

1. `secret "drill-cert" not found`: the volume must use `secretName: drill-certs`.
2. `couldn't find key DRILL_MODE in ConfigMap`: the key is called `MODE`, so use `key: MODE`.
3. The container starts, but is restarted again and again. The liveness probe uses port `8000`, so change it to `8080`.

All three are in `kubectl -n quarry edit deploy drill`. Watch the restart count for half a minute at the end.

</details>

<details><summary>Q17 | Join command for a new worker</summary>

```bash
kubeadm token create --ttl 3h --description worker-03 --print-join-command > /root/answers/17/join.sh
cat /root/answers/17/join.sh
kubeadm token list
```

</details>
