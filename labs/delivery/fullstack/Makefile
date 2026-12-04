SHELL := /bin/bash
.DEFAULT_GOAL := help

help: ## 显示命令
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-12s\033[0m %s\n", $$1, $$2}'

up: ## 完整平台：平台 → 数据 → Nacos → 可观测 → 应用 → GitOps
	./scripts/bootstrap.sh all

platform: ## 只装平台组件（MetalLB/Istio/Higress/Gitea/Harbor/ArgoCD/Tekton）
	./scripts/bootstrap.sh platform

data: ## 数据底座
	./scripts/bootstrap.sh data

nacos: ## Nacos 集群与配置初始化
	./scripts/bootstrap.sh nacos

observability: ## OTel/Prometheus/Loki/Tempo/Grafana/告警
	./scripts/bootstrap.sh observability

shop: ## 应用与 Ingress
	./scripts/bootstrap.sh shop

gitops: ## Argo CD App of Apps
	./scripts/bootstrap.sh gitops

local: ## kind 本地精简栈
	./scripts/local-kind.sh up

local-test: ## 本地栈冒烟
	./scripts/local-kind.sh test

test: ## 离线验收：YAML/Kustomize/Go/Rust/Java
	./scripts/verify.sh

e2e: ## 集群验收 + 端到端
	./scripts/verify.sh --cluster

smoke: ## 入口冒烟（含限流、幂等）
	./scripts/smoke.sh

np-test: ## NetworkPolicy 实测（kind + Calico）
	./scripts/networkpolicy-test.sh

e2e-kind: ## 本地完整数据流（kind：MySQL/Redis/Nacos/Kafka + 四服务）
	CLUSTER=shop-e2e ./scripts/local-kind.sh up
	./scripts/local-kind.sh test

down: ## 删除演示命名空间（平台组件保留）
	./scripts/bootstrap.sh --delete shop
	./scripts/bootstrap.sh --delete nacos
	./scripts/bootstrap.sh --delete observability
	./scripts/bootstrap.sh --delete data

.PHONY: help up platform data nacos observability shop gitops local local-test test e2e smoke np-test e2e-kind down
