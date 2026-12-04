#!/usr/bin/env bash
# 从最近一次 mysqldump 恢复到 shop_restore，并对比 orders 行数。
set -euo pipefail

kubectl -n data get pvc mysql-backup >/dev/null
kubectl -n data delete job mysql-restore --ignore-not-found >/dev/null

cat <<'YAML' | kubectl apply -f -
apiVersion: batch/v1
kind: Job
metadata:
  name: mysql-restore
  namespace: data
spec:
  backoffLimit: 0
  template:
    spec:
      restartPolicy: Never
      containers:
        - name: restore
          image: mysql:8.4
          env:
            - name: MYSQL_PWD
              valueFrom:
                secretKeyRef: {name: shop-mysql-init, key: shopPassword}
          command: ["sh", "-ec"]
          args:
            - |
              DUMP=$(ls -1t /backup/*.sql | head -1)
              echo "restoring $DUMP"
              mysql -h shop-mysql.data.svc.cluster.local -ushop \
                -e "DROP DATABASE IF EXISTS shop_restore; CREATE DATABASE shop_restore"
              mysql -h shop-mysql.data.svc.cluster.local -ushop shop_restore < "$DUMP"
              echo "source orders: $(mysql -N -h shop-mysql.data.svc.cluster.local -ushop shop -e 'SELECT COUNT(*) FROM orders')"
              echo "restored orders: $(mysql -N -h shop-mysql.data.svc.cluster.local -ushop shop_restore -e 'SELECT COUNT(*) FROM orders')"
              echo "source outbox: $(mysql -N -h shop-mysql.data.svc.cluster.local -ushop shop -e 'SELECT COUNT(*) FROM outbox_events')"
              echo "restored outbox: $(mysql -N -h shop-mysql.data.svc.cluster.local -ushop shop_restore -e 'SELECT COUNT(*) FROM outbox_events')"
          volumeMounts:
            - {name: backup, mountPath: /backup}
      volumes:
        - name: backup
          persistentVolumeClaim: {claimName: mysql-backup}
YAML

kubectl -n data wait --for=condition=complete job/mysql-restore --timeout=10m
kubectl -n data logs job/mysql-restore
