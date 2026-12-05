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
	"fmt"
	"time"

	appsv1 "k8s.io/api/apps/v1"
	corev1 "k8s.io/api/core/v1"
	"k8s.io/apimachinery/pkg/api/equality"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	apimeta "k8s.io/apimachinery/pkg/api/meta"
	"k8s.io/apimachinery/pkg/api/resource"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/apimachinery/pkg/util/intstr"
	"k8s.io/client-go/tools/record"
	"k8s.io/utils/ptr"
	ctrl "sigs.k8s.io/controller-runtime"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/controller/controllerutil"
	logf "sigs.k8s.io/controller-runtime/pkg/log"

	appsv1alpha1 "github.com/example/webapp-operator/api/v1alpha1"
)

const (
	webappFinalizer = "apps.example.com/webapp-cleanup"
	catalogName     = "webapp-catalog"
	conditionReady  = "Ready"
)

// WebAppReconciler 把 WebApp 调谐成 Deployment、Service 和目录登记。
type WebAppReconciler struct {
	client.Client
	Scheme   *runtime.Scheme
	Recorder record.EventRecorder
}

// +kubebuilder:rbac:groups=apps.example.com,resources=webapps,verbs=get;list;watch;create;update;patch;delete
// +kubebuilder:rbac:groups=apps.example.com,resources=webapps/status,verbs=get;update;patch
// +kubebuilder:rbac:groups=apps.example.com,resources=webapps/finalizers,verbs=update
// +kubebuilder:rbac:groups=apps,resources=deployments,verbs=get;list;watch;create;update;patch;delete
// +kubebuilder:rbac:groups="",resources=services;configmaps,verbs=get;list;watch;create;update;patch;delete
// +kubebuilder:rbac:groups="",resources=events,verbs=create;patch

// Reconcile 读取一次期望状态，把集群推向它，然后把观测结果写回 status。
// 任何一步失败都直接返回 error，controller-runtime 会按指数退避重新入队。
func (r *WebAppReconciler) Reconcile(ctx context.Context, req ctrl.Request) (ctrl.Result, error) {
	log := logf.FromContext(ctx)

	app := &appsv1alpha1.WebApp{}
	if err := r.Get(ctx, req.NamespacedName, app); err != nil {
		return ctrl.Result{}, client.IgnoreNotFound(err)
	}

	if !app.DeletionTimestamp.IsZero() {
		return r.finalize(ctx, app)
	}

	if !controllerutil.ContainsFinalizer(app, webappFinalizer) {
		controllerutil.AddFinalizer(app, webappFinalizer)
		if err := r.Update(ctx, app); err != nil {
			return ctrl.Result{}, err
		}
	}

	deploy, err := r.ensureDeployment(ctx, app)
	if err != nil {
		r.Recorder.Eventf(app, corev1.EventTypeWarning, "DeploymentFailed", "确保 Deployment 失败: %v", err)
		return ctrl.Result{}, err
	}

	svc, err := r.ensureService(ctx, app)
	if err != nil {
		r.Recorder.Eventf(app, corev1.EventTypeWarning, "ServiceFailed", "确保 Service 失败: %v", err)
		return ctrl.Result{}, err
	}

	url := fmt.Sprintf("http://%s.%s.svc.cluster.local:%d", svc.Name, svc.Namespace, svc.Spec.Ports[0].Port)
	if err := r.ensureCatalogEntry(ctx, app, url); err != nil {
		return ctrl.Result{}, err
	}
	if err := r.syncStatus(ctx, app, deploy, url); err != nil {
		return ctrl.Result{}, err
	}

	if !apimeta.IsStatusConditionTrue(app.Status.Conditions, conditionReady) {
		log.V(1).Info("WebApp 尚未就绪", "readyReplicas", deploy.Status.ReadyReplicas, "desired", app.Spec.Replicas)
		return ctrl.Result{RequeueAfter: 30 * time.Second}, nil
	}
	return ctrl.Result{}, nil
}

// finalize 只处理 ownerReference 管不到的资源；Deployment 与 Service 交给垃圾回收。
func (r *WebAppReconciler) finalize(ctx context.Context, app *appsv1alpha1.WebApp) (ctrl.Result, error) {
	if !controllerutil.ContainsFinalizer(app, webappFinalizer) {
		return ctrl.Result{}, nil
	}

	if err := r.removeCatalogEntry(ctx, app); err != nil {
		r.Recorder.Eventf(app, corev1.EventTypeWarning, "CleanupFailed", "清理目录登记失败: %v", err)
		return ctrl.Result{}, err
	}

	controllerutil.RemoveFinalizer(app, webappFinalizer)
	if err := r.Update(ctx, app); err != nil {
		return ctrl.Result{}, err
	}
	r.Recorder.Eventf(app, corev1.EventTypeNormal, "CleanedUp", "已移除 %s 的目录登记", app.Name)
	return ctrl.Result{}, nil
}

// ensureDeployment 先读后判：只有自己拥有的字段发生变化才发 Patch。
// 这样不会覆盖 API Server 给 Pod 模板补的默认值，也不会在第二次调和时制造空写入。
func (r *WebAppReconciler) ensureDeployment(ctx context.Context, app *appsv1alpha1.WebApp) (*appsv1.Deployment, error) {
	key := client.ObjectKey{Namespace: app.Namespace, Name: app.Name}
	deploy := &appsv1.Deployment{}
	err := r.Get(ctx, key, deploy)
	if apierrors.IsNotFound(err) {
		deploy = desiredDeployment(app)
		if err := controllerutil.SetControllerReference(app, deploy, r.Scheme); err != nil {
			return nil, err
		}
		if err := r.Create(ctx, deploy); err != nil {
			return nil, err
		}
		r.Recorder.Eventf(app, corev1.EventTypeNormal, "DeploymentCreated", "创建 Deployment %s", deploy.Name)
		return deploy, nil
	}
	if err != nil {
		return nil, err
	}

	if len(deploy.Spec.Template.Spec.Containers) == 0 || len(deploy.Spec.Template.Spec.Containers[0].Ports) == 0 {
		return nil, fmt.Errorf("Deployment %s 被外部修改：缺少容器或端口", deploy.Name)
	}

	container := &deploy.Spec.Template.Spec.Containers[0]
	if deploy.Spec.Replicas != nil &&
		*deploy.Spec.Replicas == app.Spec.Replicas &&
		container.Image == app.Spec.Image &&
		container.Ports[0].ContainerPort == app.Spec.Port {
		return deploy, nil
	}

	patch := client.MergeFrom(deploy.DeepCopy())
	replicas := app.Spec.Replicas
	deploy.Spec.Replicas = &replicas
	container.Image = app.Spec.Image
	container.Ports[0].ContainerPort = app.Spec.Port
	if err := r.Patch(ctx, deploy, patch); err != nil {
		return nil, err
	}
	r.Recorder.Eventf(app, corev1.EventTypeNormal, "DeploymentUpdated", "更新 Deployment %s 到镜像 %s", deploy.Name, app.Spec.Image)
	return deploy, nil
}

func desiredDeployment(app *appsv1alpha1.WebApp) *appsv1.Deployment {
	labels := labelsFor(app)
	replicas := app.Spec.Replicas
	return &appsv1.Deployment{
		ObjectMeta: metav1.ObjectMeta{
			Name:      app.Name,
			Namespace: app.Namespace,
			Labels:    labels,
		},
		Spec: appsv1.DeploymentSpec{
			Replicas: &replicas,
			Selector: &metav1.LabelSelector{MatchLabels: labels},
			Template: corev1.PodTemplateSpec{
				ObjectMeta: metav1.ObjectMeta{Labels: labels},
				Spec: corev1.PodSpec{
					SecurityContext: &corev1.PodSecurityContext{
						RunAsNonRoot:   ptr.To(true),
						SeccompProfile: &corev1.SeccompProfile{Type: corev1.SeccompProfileTypeRuntimeDefault},
					},
					Containers: []corev1.Container{{
						Name:  "webapp",
						Image: app.Spec.Image,
						Ports: []corev1.ContainerPort{{
							Name:          "http",
							ContainerPort: app.Spec.Port,
							Protocol:      corev1.ProtocolTCP,
						}},
						ReadinessProbe: &corev1.Probe{
							ProbeHandler: corev1.ProbeHandler{
								HTTPGet: &corev1.HTTPGetAction{Path: "/", Port: intstr.FromString("http")},
							},
							InitialDelaySeconds: 2,
							PeriodSeconds:       5,
						},
						Resources: corev1.ResourceRequirements{
							Requests: corev1.ResourceList{
								corev1.ResourceCPU:    resource.MustParse("50m"),
								corev1.ResourceMemory: resource.MustParse("64Mi"),
							},
							Limits: corev1.ResourceList{
								corev1.ResourceMemory: resource.MustParse("128Mi"),
							},
						},
						SecurityContext: &corev1.SecurityContext{
							AllowPrivilegeEscalation: ptr.To(false),
							Capabilities:             &corev1.Capabilities{Drop: []corev1.Capability{"ALL"}},
						},
					}},
				},
			},
		},
	}
}

// ensureService 只改 selector 和 port；ClusterIP 等字段由 API Server 持有，不能覆盖。
func (r *WebAppReconciler) ensureService(ctx context.Context, app *appsv1alpha1.WebApp) (*corev1.Service, error) {
	key := client.ObjectKey{Namespace: app.Namespace, Name: app.Name}
	svc := &corev1.Service{}
	err := r.Get(ctx, key, svc)
	if apierrors.IsNotFound(err) {
		svc = &corev1.Service{
			ObjectMeta: metav1.ObjectMeta{
				Name:      app.Name,
				Namespace: app.Namespace,
				Labels:    labelsFor(app),
			},
			Spec: corev1.ServiceSpec{
				Selector: labelsFor(app),
				Ports: []corev1.ServicePort{{
					Name:       "http",
					Port:       app.Spec.Port,
					TargetPort: intstr.FromString("http"),
					Protocol:   corev1.ProtocolTCP,
				}},
			},
		}
		if err := controllerutil.SetControllerReference(app, svc, r.Scheme); err != nil {
			return nil, err
		}
		if err := r.Create(ctx, svc); err != nil {
			return nil, err
		}
		r.Recorder.Eventf(app, corev1.EventTypeNormal, "ServiceCreated", "创建 Service %s", svc.Name)
		return svc, nil
	}
	if err != nil {
		return nil, err
	}

	if len(svc.Spec.Ports) == 1 &&
		equality.Semantic.DeepEqual(svc.Spec.Selector, labelsFor(app)) &&
		svc.Spec.Ports[0].Port == app.Spec.Port {
		return svc, nil
	}

	patch := client.MergeFrom(svc.DeepCopy())
	svc.Spec.Selector = labelsFor(app)
	if len(svc.Spec.Ports) == 0 {
		svc.Spec.Ports = []corev1.ServicePort{{
			Name:       "http",
			Port:       app.Spec.Port,
			TargetPort: intstr.FromString("http"),
			Protocol:   corev1.ProtocolTCP,
		}}
	} else {
		svc.Spec.Ports[0].Port = app.Spec.Port
		svc.Spec.Ports[0].TargetPort = intstr.FromString("http")
	}
	if err := r.Patch(ctx, svc, patch); err != nil {
		return nil, err
	}
	return svc, nil
}

// ensureCatalogEntry 维护一个同命名空间共享的 ConfigMap。
// 它被多个 WebApp 共同写入，因此不能设置 controller ownerReference，删除时必须走 finalizer。
func (r *WebAppReconciler) ensureCatalogEntry(ctx context.Context, app *appsv1alpha1.WebApp, url string) error {
	cm := &corev1.ConfigMap{}
	key := client.ObjectKey{Namespace: app.Namespace, Name: catalogName}
	err := r.Get(ctx, key, cm)
	if apierrors.IsNotFound(err) {
		cm = &corev1.ConfigMap{
			ObjectMeta: metav1.ObjectMeta{
				Name:      catalogName,
				Namespace: app.Namespace,
				Labels:    map[string]string{"app.kubernetes.io/managed-by": "webapp-operator"},
			},
			Data: map[string]string{app.Name: url},
		}
		return r.Create(ctx, cm)
	}
	if err != nil {
		return err
	}
	if cm.Data[app.Name] == url {
		return nil
	}
	if cm.Data == nil {
		cm.Data = map[string]string{}
	}
	cm.Data[app.Name] = url
	return r.Update(ctx, cm)
}

func (r *WebAppReconciler) removeCatalogEntry(ctx context.Context, app *appsv1alpha1.WebApp) error {
	cm := &corev1.ConfigMap{}
	key := client.ObjectKey{Namespace: app.Namespace, Name: catalogName}
	if err := r.Get(ctx, key, cm); err != nil {
		return client.IgnoreNotFound(err)
	}
	if _, ok := cm.Data[app.Name]; !ok {
		return nil
	}
	delete(cm.Data, app.Name)
	return r.Update(ctx, cm)
}

// syncStatus 只在内容变化时写 /status，避免每次调和都递增 resourceVersion。
func (r *WebAppReconciler) syncStatus(ctx context.Context, app *appsv1alpha1.WebApp, deploy *appsv1.Deployment, url string) error {
	before := app.Status.DeepCopy()
	beforeReady := apimeta.IsStatusConditionTrue(app.Status.Conditions, conditionReady)

	app.Status.ObservedGeneration = app.Generation
	app.Status.ReadyReplicas = deploy.Status.ReadyReplicas
	app.Status.URL = url

	// Ready 表示滚动更新完成且全部副本就绪；只看 ReadyReplicas 会漏掉卡住的发布。
	ready := deploy.Status.ObservedGeneration >= deploy.Generation &&
		deploy.Status.ReadyReplicas == app.Spec.Replicas &&
		deploy.Status.UpdatedReplicas == app.Spec.Replicas

	cond := metav1.Condition{
		Type:               conditionReady,
		ObservedGeneration: app.Generation,
		LastTransitionTime: metav1.Now(),
	}
	if ready {
		cond.Status = metav1.ConditionTrue
		cond.Reason = "DeploymentReady"
		cond.Message = fmt.Sprintf("%d/%d 副本就绪，滚动更新完成", deploy.Status.ReadyReplicas, app.Spec.Replicas)
	} else {
		cond.Status = metav1.ConditionFalse
		cond.Reason = "DeploymentProgressing"
		cond.Message = fmt.Sprintf("就绪 %d/%d，已更新 %d/%d",
			deploy.Status.ReadyReplicas, app.Spec.Replicas,
			deploy.Status.UpdatedReplicas, app.Spec.Replicas)
	}
	apimeta.SetStatusCondition(&app.Status.Conditions, cond)

	if equality.Semantic.DeepEqual(before, &app.Status) {
		return nil
	}
	if err := r.Status().Update(ctx, app); err != nil {
		return err
	}
	if beforeReady != ready {
		state := "未就绪"
		if ready {
			state = "就绪"
		}
		r.Recorder.Eventf(app, corev1.EventTypeNormal, "ReadyChanged", "WebApp %s", state)
	}
	return nil
}

func labelsFor(app *appsv1alpha1.WebApp) map[string]string {
	return map[string]string{
		"app.kubernetes.io/name":       "webapp",
		"app.kubernetes.io/instance":   app.Name,
		"app.kubernetes.io/managed-by": "webapp-operator",
	}
}

// SetupWithManager 让 Deployment / Service 的变更也触发调和，避免只靠定时重试。
func (r *WebAppReconciler) SetupWithManager(mgr ctrl.Manager) error {
	return ctrl.NewControllerManagedBy(mgr).
		For(&appsv1alpha1.WebApp{}).
		Owns(&appsv1.Deployment{}).
		Owns(&corev1.Service{}).
		Named("webapp").
		Complete(r)
}
