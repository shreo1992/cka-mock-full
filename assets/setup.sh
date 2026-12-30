#!/usr/bin/env bash
# Prepares the full exam. Log: /var/log/cka-mock-setup.log
set -uo pipefail
DIR=/opt/cka-mock
IMG=busybox:1.36
FAILED=0
export KUBECONFIG=${KUBECONFIG:-/root/.kube/config}

say() { echo "[$(date +%T)] $*"; }
bad() { say "PROBLEM: $*"; echo "$*" >>"$DIR/problems"; FAILED=1; }
rm -f "$DIR/problems" "$DIR/start"
mkdir -p /root/answers/{1..17} /root/kustomize/base /root/kustomize/overlays/staging /root/charts/beacon/templates /root/crd
install -m 755 "$DIR/exam" /usr/local/bin/exam

say "Waiting for the cluster"
for _ in $(seq 1 90); do kubectl get nodes >/dev/null 2>&1 && break; sleep 2; done
kubectl wait --for=condition=Ready nodes --all --timeout=180s || bad "not all nodes are Ready"

say "Checking tools"
command -v jq >/dev/null || { apt-get update -qq; apt-get install -y -qq jq; }
command -v jq >/dev/null || bad "jq could not be installed"
if ! command -v helm >/dev/null; then
  curl -fsSL https://get.helm.sh/helm-v3.19.0-linux-amd64.tar.gz | tar xz -C /tmp &&
    install -m 755 /tmp/linux-amd64/helm /usr/local/bin/helm
fi
command -v helm >/dev/null || bad "helm could not be installed (question 8)"
if ! kubectl get sc -o jsonpath='{.items[*].provisioner}' | grep rancher.io/local-path >/dev/null; then
  kubectl apply -f https://raw.githubusercontent.com/rancher/local-path-provisioner/v0.0.32/deploy/local-path-storage.yaml ||
    bad "local-path provisioner could not be installed (question 6)"
fi

if ! kubectl get crd httproutes.gateway.networking.k8s.io >/dev/null 2>&1; then
  kubectl apply --server-side -f https://github.com/kubernetes-sigs/gateway-api/releases/download/v1.4.0/standard-install.yaml ||
    bad "Gateway API CRDs could not be installed (question 10)"
fi
kubectl wait --for=condition=Established crd/gatewayclasses.gateway.networking.k8s.io --timeout=60s

say "Creating workloads"
for ns in pilot harbor ledger bank partner vault orbit signals ops-tools shop data pulse-staging rush mesh media quarry; do
  kubectl create ns "$ns" --dry-run=client -o yaml | kubectl apply -f -
done
kubectl label ns partner team=partner --overwrite

# simple web server Deployment: namespace name port...
web() {
  local ns=$1 name=$2 cmd="mkdir -p /www; echo $2 > /www/index.html;" p
  shift 2
  for p in "${@:2}"; do cmd+=" httpd -p $p -h /www;"; done
  cmd+=" exec httpd -f -p $1 -h /www"
  kubectl apply -f - <<EOF
apiVersion: apps/v1
kind: Deployment
metadata: {name: $name, namespace: $ns, labels: {app: $name}}
spec:
  selector: {matchLabels: {app: $name}}
  template:
    metadata: {labels: {app: $name}}
    spec:
      terminationGracePeriodSeconds: 1
      containers:
      - name: $name
        image: $IMG
        command: ["sh", "-c", "$cmd"]
EOF
}

# Q3
web harbor frontend 8080
kubectl -n harbor create cm release-flags --from-literal=rollout=gradual --dry-run=client -o yaml | kubectl apply -f -
kubectl -n harbor create cm billing-flags --from-literal=currency=SAR --dry-run=client -o yaml | kubectl apply -f -

# Q4
kubectl apply -f - <<EOF
apiVersion: apps/v1
kind: Deployment
metadata: {name: ledger, namespace: ledger, labels: {app: ledger}}
spec:
  replicas: 1
  selector: {matchLabels: {app: ledger}}
  template:
    metadata: {labels: {app: ledger}}
    spec:
      terminationGracePeriodSeconds: 1
      containers:
      - name: app
        image: $IMG
        command:
        - sh
        - -c
        - mkdir -p /var/log/ledger; while true; do echo "\$(date) ledger entry" >> /var/log/ledger/app.log; sleep 2; done
EOF

# Q5
web bank web 8080; web bank api 8080 9090; web bank db 5432; web bank rogue 8080; web partner client 8080
kubectl -n bank expose deploy api --port 8080 --dry-run=client -o yaml | kubectl apply -f -
kubectl -n bank expose deploy db --port 5432 --dry-run=client -o yaml | kubectl apply -f -

# Q7
kubectl apply -f - <<EOF
apiVersion: apps/v1
kind: Deployment
metadata: {name: tracker, namespace: orbit, labels: {app: tracker}}
spec:
  replicas: 2
  selector: {matchLabels: {app: tracker}}
  template:
    metadata: {labels: {app: tracker}}
    spec:
      terminationGracePeriodSeconds: 1
      containers:
      - name: tracker
        image: $IMG
        command: ["sh", "-c", "mkdir -p /www; echo tracker online > /www/index.html; echo ok > /www/ready; exec httpd -f -p 8080 -h /www"]
        ports: [{containerPort: 8080}]
        readinessProbe:
          httpGet: {path: /ready, port: 8081}
          periodSeconds: 3
---
apiVersion: v1
kind: Service
metadata: {name: tracker, namespace: orbit}
spec:
  selector: {app: traker}
  ports: [{port: 80, targetPort: 80}]
EOF

# Q8
cat >/root/charts/beacon/Chart.yaml <<'EOF'
apiVersion: v2
name: beacon
description: Small demo web server
version: 0.1.0
appVersion: "1.0"
EOF
cat >/root/charts/beacon/values.yaml <<'EOF'
# number of Pods
replicaCount: 1
image:
  repository: busybox
  tag: "1.36"
# text served by the web server
message: hello
EOF
cat >/root/charts/beacon/templates/deployment.yaml <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: {{ .Release.Name }}
  labels:
    app: {{ .Release.Name }}
spec:
  replicas: {{ .Values.replicaCount }}
  selector:
    matchLabels:
      app: {{ .Release.Name }}
  template:
    metadata:
      labels:
        app: {{ .Release.Name }}
    spec:
      terminationGracePeriodSeconds: 1
      containers:
      - name: web
        image: "{{ .Values.image.repository }}:{{ .Values.image.tag }}"
        command: ["sh", "-c", "mkdir -p /www; echo $MESSAGE > /www/index.html; exec httpd -f -p 8080 -h /www"]
        env:
        - name: MESSAGE
          value: {{ .Values.message | quote }}
EOF
if command -v helm >/dev/null && ! helm -n signals status beacon >/dev/null 2>&1; then
  helm -n signals install beacon /root/charts/beacon --wait --timeout 150s || bad "helm release beacon"
  # the broken upgrade: Pods of the new revision can never pull this image
  helm -n signals upgrade beacon /root/charts/beacon --set image.tag=0.0.0-broken --set replicaCount=2 || bad "helm upgrade beacon"
fi

# Q9
cat >/root/crd/backupplan-crd.yaml <<'EOF'
apiVersion: apiextensions.k8s.io/v1
kind: CustomResourceDefinition
metadata:
  name: backupplans.ops.example.io
spec:
  group: ops.example.io
  scope: Namespaced
  names:
    kind: BackupPlan
    plural: backupplans
    singular: backupplan
    shortNames: [bplan]
  versions:
  - name: v1
    served: true
    storage: true
    schema:
      openAPIV3Schema:
        type: object
        properties:
          spec:
            type: object
            required: [schedule, target]
            properties:
              schedule:
                type: string
                description: Cron expression that defines when the backup runs.
              retentionDays:
                type: integer
                minimum: 1
                maximum: 365
                description: How many days a finished backup is kept before it is removed.
              target:
                type: string
                enum: [etcd, volumes]
                description: What is backed up.
    additionalPrinterColumns:
    - {name: Schedule, type: string, jsonPath: .spec.schedule}
    - {name: Target, type: string, jsonPath: .spec.target}
EOF

# Q10
T=$(mktemp -d)
openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj "/CN=shop.example.local" -keyout "$T/k" -out "$T/c" 2>/dev/null
kubectl -n shop create secret tls shop-tls --cert "$T/c" --key "$T/k" --dry-run=client -o yaml | kubectl apply -f -
kubectl apply -f - <<EOF || bad "question 10 resources"
apiVersion: gateway.networking.k8s.io/v1
kind: GatewayClass
metadata: {name: mock-gateway}
spec: {controllerName: example.io/mock-gateway}
---
apiVersion: v1
kind: Service
metadata: {name: storefront, namespace: shop}
spec: {selector: {app: storefront}, ports: [{port: 80, targetPort: 8080}]}
---
apiVersion: v1
kind: Service
metadata: {name: cart, namespace: shop}
spec: {selector: {app: cart}, ports: [{port: 80, targetPort: 8080}]}
---
apiVersion: v1
kind: Service
metadata: {name: cart-v2, namespace: shop}
spec: {selector: {app: cart-v2}, ports: [{port: 80, targetPort: 8080}]}
---
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata: {name: shop, namespace: shop}
spec:
  tls: [{hosts: [shop.example.local], secretName: shop-tls}]
  rules:
  - host: shop.example.local
    http:
      paths:
      - {path: /cart, pathType: Prefix, backend: {service: {name: cart, port: {number: 80}}}}
      - {path: /, pathType: Prefix, backend: {service: {name: storefront, port: {number: 80}}}}
EOF

# Q11
kubectl apply -f - <<EOF
apiVersion: v1
kind: Service
metadata: {name: postgres, namespace: data}
spec: {selector: {app: postgres}, ports: [{port: 5432}]}
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: dnscheck, namespace: data}
spec:
  selector: {matchLabels: {app: dnscheck}}
  template:
    metadata: {labels: {app: dnscheck}}
    spec:
      terminationGracePeriodSeconds: 1
      containers: [{name: dnscheck, image: $IMG, command: [sleep, 1d]}]
EOF

# Q12
cat >/root/kustomize/base/kustomization.yaml <<'EOF'
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
- deployment.yaml
- service.yaml
EOF
cat >/root/kustomize/base/deployment.yaml <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: pulse
spec:
  replicas: 1
  selector:
    matchLabels:
      app: pulse
  template:
    metadata:
      labels:
        app: pulse
    spec:
      terminationGracePeriodSeconds: 1
      containers:
      - name: pulse
        image: busybox:1.36
        command: ["sh", "-c", "mkdir -p /www; echo pulse > /www/index.html; exec httpd -f -p 8080 -h /www"]
        envFrom:
        - configMapRef:
            name: pulse-config
EOF
cat >/root/kustomize/base/service.yaml <<'EOF'
apiVersion: v1
kind: Service
metadata:
  name: pulse
spec:
  selector:
    app: pulse
  ports:
  - port: 80
    targetPort: 8080
EOF
cat /root/kustomize/base/* | sha256sum >"$DIR/base.sha"

# Q13
kubectl apply -f - <<EOF
apiVersion: apps/v1
kind: Deployment
metadata: {name: checkout, namespace: rush}
spec:
  replicas: 1
  selector: {matchLabels: {app: checkout}}
  template:
    metadata: {labels: {app: checkout}}
    spec:
      terminationGracePeriodSeconds: 1
      containers: [{name: checkout, image: $IMG, command: [sleep, 1d]}]
EOF

# Q15: the PV still remembers a claim that no longer exists, so it is Released
if ! kubectl get pv media-pv >/dev/null 2>&1; then
  kubectl apply -f - <<EOF
apiVersion: v1
kind: PersistentVolume
metadata: {name: media-pv}
spec:
  capacity: {storage: 1Gi}
  accessModes: [ReadWriteOnce]
  persistentVolumeReclaimPolicy: Retain
  storageClassName: manual-media
  hostPath: {path: /opt/media, type: DirectoryOrCreate}
  claimRef:
    apiVersion: v1
    kind: PersistentVolumeClaim
    namespace: media
    name: media-old
    uid: 5f0c7f0e-3a51-4a0f-9a55-0d6f7f0b1c22
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata: {name: media-pvc, namespace: media}
spec:
  storageClassName: manual
  accessModes: [ReadWriteMany]
  resources: {requests: {storage: 2Gi}}
EOF
  kubectl get pv media-pv -o jsonpath='{.metadata.uid}' >"$DIR/media-pv.uid"
fi
kubectl apply -f - <<EOF
apiVersion: apps/v1
kind: Deployment
metadata: {name: player, namespace: media}
spec:
  replicas: 1
  strategy: {type: Recreate}
  selector: {matchLabels: {app: player}}
  template:
    metadata: {labels: {app: player}}
    spec:
      terminationGracePeriodSeconds: 1
      containers:
      - name: player
        image: $IMG
        command: [sleep, 1d]
        volumeMounts: [{name: media, mountPath: /media}]
      volumes:
      - name: media
        persistentVolumeClaim: {claimName: media-claim}
EOF

# Q16
kubectl -n quarry create cm drill-config --from-literal=MODE=deep --from-literal=SPEED=3 --dry-run=client -o yaml | kubectl apply -f -
kubectl -n quarry get secret drill-certs >/dev/null 2>&1 ||
  kubectl -n quarry create secret tls drill-certs --cert "$T/c" --key "$T/k"
rm -rf "$T"
kubectl -n quarry get cm/drill-config secret/drill-certs -o json | jq -cS '[.items[].data]' | sha256sum >"$DIR/quarry.sha"
kubectl apply -f - <<EOF
apiVersion: apps/v1
kind: Deployment
metadata: {name: drill, namespace: quarry}
spec:
  replicas: 1
  strategy: {type: Recreate}
  selector: {matchLabels: {app: drill}}
  template:
    metadata: {labels: {app: drill}}
    spec:
      terminationGracePeriodSeconds: 1
      containers:
      - name: drill
        image: $IMG
        command: ["sh", "-c", "mkdir -p /www; echo drilling > /www/index.html; exec httpd -f -p 8080 -h /www"]
        env:
        - name: DRILL_MODE
          valueFrom: {configMapKeyRef: {name: drill-config, key: DRILL_MODE}}
        livenessProbe:
          httpGet: {path: /, port: 8000}
          initialDelaySeconds: 5
          periodSeconds: 5
        volumeMounts: [{name: certs, mountPath: /certs, readOnly: true}]
      volumes:
      - name: certs
        secret: {secretName: drill-cert}
EOF

say "Waiting for workloads"
for d in harbor/frontend ledger/ledger bank/web bank/api bank/db bank/rogue partner/client data/dnscheck rush/checkout; do
  kubectl -n "${d%/*}" rollout status "deploy/${d#*/}" --timeout=180s || bad "deployment $d is not ready"
done

# Q1 and Q2 come last, because they break the scheduler and node01
say "Final preparation"
M=/etc/kubernetes/manifests/kube-scheduler.yaml
if [ -f "$M" ]; then
  [ -f "$DIR/.scheduler.orig" ] || cp "$M" "$DIR/.scheduler.orig"
  sed -e 's#--kubeconfig=/etc/kubernetes/scheduler.conf#--kubeconfig=/etc/kubernetes/scheduler.config#' \
    -e 's#--leader-elect=true#--leader-elected=true#' "$DIR/.scheduler.orig" >/tmp/.sched
  cp /tmp/.sched "$M"; rm -f /tmp/.sched
  for _ in $(seq 1 45); do
    kubectl -n kube-system get pod -l component=kube-scheduler -o jsonpath='{.items[*].status.containerStatuses[*].ready}' |
      grep true >/dev/null || break
    sleep 2
  done
else
  bad "no kube-scheduler manifest found (question 1)"
fi
web pilot compass 8080
kubectl -n pilot scale deploy compass --replicas=2

if ssh -o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=no node01 bash -s <<'EOF'
set -e
C=/var/lib/kubelet/config.yaml
grep -q 'clientCAFile: /etc/kubernetes/pki/ca.crt' $C
sed -i 's#clientCAFile: /etc/kubernetes/pki/ca.crt#clientCAFile: /etc/kubernetes/pki/cluster-ca.crt#' $C
systemctl disable kubelet
systemctl restart kubelet || true
EOF
then
  for _ in $(seq 1 45); do
    [ "$(kubectl get node node01 -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}')" = True ] || break
    sleep 2
  done
else
  bad "node01 could not be prepared (question 2)"
fi

date +%s >"$DIR/start"
[ "$FAILED" = 0 ] && say "Ready" || say "Ready, with problems"
