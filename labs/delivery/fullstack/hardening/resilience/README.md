# Chaos Mesh + k6 + 恢复演练

```bash
helm repo add chaos-mesh https://charts.chaos-mesh.org
helm upgrade --install chaos-mesh chaos-mesh/chaos-mesh --version 2.8.10 -n chaos-mesh --create-namespace \
  -f chaos-mesh-values.yaml

kubectl apply -f experiments/pod-kill.yaml
kubectl apply -k k6/
kubectl -n shop logs job/k6-load -f

kubectl apply -f mysql-backup-cronjob.yaml
./restore-drill.sh
```

实验结束删除 Chaos CR；备份与恢复脚本只用于实验环境。
