/*
Copyright 2026.

Licensed under the Apache License, Version 2.0 (the "License");
you may not use this file except in compliance with the License.
You may obtain a copy of the License at

    http://www.apache.org/licenses/LICENSE-2.0

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS,
WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
See the License for the specific language governing permissions and
limitations under the License.
*/

package controller

import (
	"context"
	"path/filepath"
	"strings"
	"testing"
	"time"

	appsv1 "k8s.io/api/apps/v1"
	corev1 "k8s.io/api/core/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	apimeta "k8s.io/apimachinery/pkg/api/meta"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime"
	utilruntime "k8s.io/apimachinery/pkg/util/runtime"
	clientgoscheme "k8s.io/client-go/kubernetes/scheme"
	"k8s.io/client-go/tools/record"
	ctrl "sigs.k8s.io/controller-runtime"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/client/fake"
	"sigs.k8s.io/controller-runtime/pkg/envtest"

	appsv1alpha1 "github.com/example/webapp-operator/api/v1alpha1"
)

func newScheme(t *testing.T) *runtime.Scheme {
	t.Helper()
	s := runtime.NewScheme()
	utilruntime.Must(clientgoscheme.AddToScheme(s))
	utilruntime.Must(appsv1alpha1.AddToScheme(s))
	return s
}

func newTestApp(namespace, name string) *appsv1alpha1.WebApp {
	return &appsv1alpha1.WebApp{
		ObjectMeta: metav1.ObjectMeta{Name: name, Namespace: namespace},
		Spec: appsv1alpha1.WebAppSpec{
			Image:    "nginxinc/nginx-unprivileged:1.27-alpine",
			Replicas: 2,
			Port:     8080,
		},
	}
}

// TestWebAppEnvtest 启动真实的 kube-apiserver + etcd，验证 CRD 默认值、CEL 与调和结果。
// 它不启动 manager 与 webhook，Reconcile 由测试直接调用。
func TestWebAppEnvtest(t *testing.T) {
	env := &envtest.Environment{
		CRDDirectoryPaths:     []string{filepath.Join("..", "..", "config", "crd", "bases")},
		ErrorIfCRDPathMissing: true,
	}
	cfg, err := env.Start()
	if err != nil {
		t.Fatalf("启动 envtest 失败: %v", err)
	}
	t.Cleanup(func() {
		if err := env.Stop(); err != nil {
			t.Logf("停止 envtest: %v", err)
		}
	})

	scheme := newScheme(t)
	k8sClient, err := client.New(cfg, client.Options{Scheme: scheme})
	if err != nil {
		t.Fatalf("创建 client: %v", err)
	}

	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
	t.Cleanup(cancel)

	ns := &corev1.Namespace{ObjectMeta: metav1.ObjectMeta{Name: "webapp-test"}}
	if err := k8sClient.Create(ctx, ns); err != nil && !apierrors.IsAlreadyExists(err) {
		t.Fatalf("创建 namespace: %v", err)
	}

	t.Run("reconcile creates owned resources", func(t *testing.T) {
		app := newTestApp(ns.Name, "demo")
		if err := k8sClient.Create(ctx, app); err != nil {
			t.Fatalf("创建 WebApp: %v", err)
		}
		if app.Spec.Replicas != 2 || app.Spec.Port != 8080 {
			t.Fatalf("CRD 默认值未生效: %+v", app.Spec)
		}

		r := &WebAppReconciler{
			Client:   k8sClient,
			Scheme:   scheme,
			Recorder: record.NewFakeRecorder(50),
		}
		if _, err := r.Reconcile(ctx, ctrl.Request{NamespacedName: client.ObjectKeyFromObject(app)}); err != nil {
			t.Fatalf("Reconcile: %v", err)
		}

		deploy := &appsv1.Deployment{}
		if err := k8sClient.Get(ctx, client.ObjectKeyFromObject(app), deploy); err != nil {
			t.Fatalf("读取 Deployment: %v", err)
		}
		if got := deploy.Spec.Template.Spec.Containers[0].Image; got != app.Spec.Image {
			t.Fatalf("镜像 = %q，期望 %q", got, app.Spec.Image)
		}
		if len(deploy.OwnerReferences) != 1 || deploy.OwnerReferences[0].Kind != "WebApp" {
			t.Fatalf("Deployment 缺少 controller ownerReference: %+v", deploy.OwnerReferences)
		}

		svc := &corev1.Service{}
		if err := k8sClient.Get(ctx, client.ObjectKeyFromObject(app), svc); err != nil {
			t.Fatalf("读取 Service: %v", err)
		}
		if svc.Spec.Ports[0].Port != app.Spec.Port {
			t.Fatalf("Service 端口 = %d，期望 %d", svc.Spec.Ports[0].Port, app.Spec.Port)
		}

		got := &appsv1alpha1.WebApp{}
		if err := k8sClient.Get(ctx, client.ObjectKeyFromObject(app), got); err != nil {
			t.Fatalf("读取 WebApp: %v", err)
		}
		cond := apimeta.FindStatusCondition(got.Status.Conditions, conditionReady)
		if cond == nil {
			t.Fatal("status.conditions 中没有 Ready")
		}
		if cond.Status != metav1.ConditionFalse || cond.Reason != "DeploymentProgressing" {
			t.Fatalf("Ready 条件 = %s/%s，期望 False/DeploymentProgressing", cond.Status, cond.Reason)
		}
		wantURL := "http://demo.webapp-test.svc.cluster.local:8080"
		if got.Status.URL != wantURL {
			t.Fatalf("status.url = %q，期望 %q", got.Status.URL, wantURL)
		}
	})

	t.Run("CEL rejects latest tag", func(t *testing.T) {
		app := newTestApp(ns.Name, "latest-image")
		app.Spec.Image = "nginx:latest"
		err := k8sClient.Create(ctx, app)
		if err == nil {
			t.Fatal("image:latest 应该被 CEL 拒绝")
		}
		if !strings.Contains(err.Error(), "latest") {
			t.Fatalf("错误信息应包含 CEL message，实际: %v", err)
		}
	})

	t.Run("CEL rejects replicas over ten", func(t *testing.T) {
		app := newTestApp(ns.Name, "too-many")
		app.Spec.Replicas = 11
		err := k8sClient.Create(ctx, app)
		if err == nil {
			t.Fatal("replicas:11 应该被 CEL 拒绝")
		}
		if !strings.Contains(err.Error(), "1 到 10") {
			t.Fatalf("错误信息应包含 CEL message，实际: %v", err)
		}
	})
}

// TestReconcileIsIdempotent 用 fake client 验证第二次调和不再写 Deployment。
// fake client 不做 schema 默认与 CEL 校验，正好用来单独检查控制器逻辑。
func TestReconcileIsIdempotent(t *testing.T) {
	scheme := newScheme(t)
	app := newTestApp("default", "demo")
	k8sClient := fake.NewClientBuilder().
		WithScheme(scheme).
		WithStatusSubresource(&appsv1alpha1.WebApp{}).
		WithObjects(app).
		Build()

	r := &WebAppReconciler{
		Client:   k8sClient,
		Scheme:   scheme,
		Recorder: record.NewFakeRecorder(50),
	}
	key := client.ObjectKeyFromObject(app)
	reconcile := func() {
		t.Helper()
		if _, err := r.Reconcile(context.Background(), ctrl.Request{NamespacedName: key}); err != nil {
			t.Fatalf("Reconcile: %v", err)
		}
	}

	reconcile()
	deploy := &appsv1.Deployment{}
	if err := k8sClient.Get(context.Background(), key, deploy); err != nil {
		t.Fatalf("读取 Deployment: %v", err)
	}
	firstRV := deploy.ResourceVersion

	reconcile()
	if err := k8sClient.Get(context.Background(), key, deploy); err != nil {
		t.Fatalf("读取 Deployment: %v", err)
	}
	if deploy.ResourceVersion != firstRV {
		t.Fatalf("第二次调和写入了 Deployment: resourceVersion %s -> %s", firstRV, deploy.ResourceVersion)
	}

	cm := &corev1.ConfigMap{}
	if err := k8sClient.Get(context.Background(), client.ObjectKey{Namespace: "default", Name: catalogName}, cm); err != nil {
		t.Fatalf("读取目录 ConfigMap: %v", err)
	}
	if cm.Data["demo"] == "" {
		t.Fatal("目录 ConfigMap 中没有 demo 的登记")
	}
}
