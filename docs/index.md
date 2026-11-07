---
template: home.html
title: 首页
hide:
  - navigation
  - toc
---



<section class="home-hero">
  <div class="home-hero__inner">
    <div class="home-hero__copy">
      <span class="home-eyebrow">Cloud Native Field Guide · 2026</span>
      <h1>把 Kubernetes<br><em>学成一套系统</em></h1>
      <p class="home-lede">
        从一台机器到一个生产级集群。核心对象、网络、存储、可观测性与交付流水线，
        用可复现的实验串成一张完整的知识地图——不只告诉你「怎么敲」，更解释「为什么」。
      </p>
      <div class="home-actions">
        <a class="home-btn home-btn--primary" href="start/">
          开始学习
          <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"><path d="M5 12h14M13 6l6 6-6 6"/></svg>
        </a>
        <a class="home-btn home-btn--ghost" href="appendix/source-map/">
          查看内容地图
        </a>
      </div>
      <div class="home-hero__meta">
        <div><b>33</b><span>章节</span></div>
        <div><b>40+</b><span>动手实验</span></div>
        <div><b>15+</b><span>平台组件</span></div>
        <div><b>100%</b><span>中文可复制</span></div>
      </div>
    </div>

    <div class="home-visual">
      <div class="terminal">
        <div class="terminal__bar">
          <i></i><i></i><i></i>
          <span>~/k8s-lab — zsh</span>
        </div>
        <pre><code><span class="p">$</span> kubectl get nodes
NAME            STATUS   ROLES           AGE
control-plane   <span class="ok">Ready</span>    control-plane   12d
worker-01       <span class="ok">Ready</span>    &lt;none&gt;          12d
worker-02       <span class="ok">Ready</span>    &lt;none&gt;          12d

<span class="p">$</span> kubectl apply -f app/
deployment.apps/web          <span class="ok">created</span>
service/web                  <span class="ok">created</span>
ingress.networking.k8s.io/web <span class="ok">created</span>

<span class="p">$</span> kubectl get pods -l app=web
NAME                   READY   STATUS
web-7d9c8f6b4-2xk9p    <span class="ok">2/2     Running</span>
web-7d9c8f6b4-9m4qz    <span class="ok">2/2     Running</span>

<span class="p">$</span> curl -s https://web.lab/healthz
<span class="ok">{"status":"ok","version":"1.4.2"}</span>
<span class="dim"># 集群就绪，开始下一章 →</span></code></pre>
        <pre class="terminal__mobile"><code><span class="p">$</span> kubectl get nodes
control-plane   <span class="ok">Ready</span>
worker-01       <span class="ok">Ready</span>
worker-02       <span class="ok">Ready</span>

<span class="p">$</span> kubectl apply -f app/
deployment.apps/web  <span class="ok">created</span>
service/web          <span class="ok">created</span>

<span class="p">$</span> kubectl get pods
web-7d9c8f6b4-2xk9p  <span class="ok">Running</span>
web-7d9c8f6b4-9m4qz  <span class="ok">Running</span>

<span class="dim"># 集群就绪，开始下一章 →</span></code></pre>
      </div>
      <div class="home-float home-float--one">
        <span class="home-float__dot"></span>
        <b>3/3</b> 节点 Ready
      </div>
      <div class="home-float home-float--two">
        <b>PVC</b> Bound · 20Gi
      </div>
    </div>
  </div>
</section>

<div class="home-stats-wrap">
  <div class="home-stats">
    <div class="home-stat"><b>33</b><span>结构化章节</span></div>
    <div class="home-stat"><b>40+</b><span>可运行实验</span></div>
    <div class="home-stat"><b>4</b><span>节点实验拓扑</span></div>
    <div class="home-stat"><b>0</b><span>需要付费的步骤</span></div>
  </div>
</div>

<section class="home-section">
  <div class="home-section__head">
    <div>
      <span class="home-kicker">Learning Path</span>
      <h2>五个阶段，从会用到会用对</h2>
      <p class="home-section__sub">每个阶段都有明确的产出物和验收标准，不必按顺序，但建议按依赖关系推进。</p>
    </div>
    <a class="home-more" href="start/">查看完整路线 <span>→</span></a>
  </div>

  <div class="path-grid">
    <a class="path-card" href="start/">
      <span class="path-card__num">01 — FOUNDATION</span>
      <h3>建立实验环境</h3>
      <p>选型、系统预检、kubeadm 集群、第一个工作负载。先把「能跑」变成「可复现」。</p>
      <div class="path-card__foot"><span>4 章</span><span>→</span></div>
    </a>
    <a class="path-card" href="core/">
      <span class="path-card__num">02 — CORE OBJECTS</span>
      <h3>掌握核心对象</h3>
      <p>Pod、工作负载、配置、存储、Service 与安全上下文，建立声明式 API 的心智模型。</p>
      <div class="path-card__foot"><span>7 章</span><span>→</span></div>
    </a>
    <a class="path-card" href="platform/">
      <span class="path-card__num">03 — PLATFORM</span>
      <h3>补齐平台能力</h3>
      <p>调度弹性、监控日志、CNI、负载均衡、CSI、证书、备份与多集群，一项项接入。</p>
      <div class="path-card__foot"><span>10 章</span><span>→</span></div>
    </a>
    <a class="path-card" href="delivery/">
      <span class="path-card__num">04 — DELIVERY</span>
      <h3>跑通交付链路</h3>
      <p>Helm、Jenkins、GitLab，再到 WordPress、微服务商城和私有云案例的端到端部署。</p>
      <div class="path-card__foot"><span>8 章</span><span>→</span></div>
    </a>
    <a class="path-card" href="appendix/troubleshooting/">
      <span class="path-card__num">05 — PRODUCTION</span>
      <h3>走向生产化</h3>
      <p>用排错手册、命令速查与检查清单，把实验环境收敛成可运维的集群。</p>
      <div class="path-card__foot"><span>附录</span><span>→</span></div>
    </a>
  </div>
</section>

<section class="home-section">
  <div class="home-section__head">
    <div>
      <span class="home-kicker">Knowledge Map</span>
      <h2>一张图看懂要学什么</h2>
      <p class="home-section__sub">按能力域组织，而不是按组件堆砌。每个域都能独立成章，也能串成一条完整链路。</p>
    </div>
  </div>

  <div class="bento">
    <a class="bento-card bento-card--core bento-card--dark" href="core/">
      <span class="bento-card__arrow">↗</span>
      <span class="bento-card__icon">
        <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="M21 16V8a2 2 0 0 0-1-1.73l-7-4a2 2 0 0 0-2 0l-7 4A2 2 0 0 0 3 8v8a2 2 0 0 0 1 1.73l7 4a2 2 0 0 0 2 0l7-4A2 2 0 0 0 21 16z"/><path d="M3.3 7 12 12l8.7-5M12 22V12"/></svg>
      </span>
      <h3>核心对象与控制器</h3>
      <p>从 API Server 的声明式模型出发，理解 Pod 生命周期、Deployment 的滚动发布、StatefulSet 的稳定身份，以及 PV/PVC 的绑定逻辑。</p>
      <div class="bento-card__tags"><span>Pod</span><span>Deployment</span><span>StatefulSet</span><span>PV / PVC</span><span>RBAC</span></div>
    </a>

    <a class="bento-card bento-card--network" href="core/network/">
      <span class="bento-card__arrow">↗</span>
      <span class="bento-card__icon">
        <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><circle cx="5" cy="6" r="2.4"/><circle cx="19" cy="6" r="2.4"/><circle cx="12" cy="18" r="2.4"/><path d="M7.2 7.2 10 15.8M16.8 7.2 14 15.8M7.4 6h9.2"/></svg>
      </span>
      <h3>网络与流量</h3>
      <p>Pod 网络模型、Service 四种类型、CoreDNS、Ingress 与 NetworkPolicy；再向上接入 Calico、Cilium、MetalLB 与灰度发布。</p>
      <div class="bento-card__tags"><span>Service</span><span>Ingress</span><span>NetworkPolicy</span><span>Cilium</span><span>MetalLB</span></div>
    </a>

    <a class="bento-card bento-card--storage" href="core/storage/">
      <span class="bento-card__arrow">↗</span>
      <span class="bento-card__icon">
        <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><ellipse cx="12" cy="5.5" rx="8" ry="3"/><path d="M4 5.5v6c0 1.66 3.58 3 8 3s8-1.34 8-3v-6"/><path d="M4 11.5v6c0 1.66 3.58 3 8 3s8-1.34 8-3v-6"/></svg>
      </span>
      <h3>存储与数据</h3>
      <p>emptyDir、hostPath、NFS 到 CSI 动态供给；OpenEBS、NFS CSI、MinIO 的对象存储接入。</p>
      <div class="bento-card__tags"><span>CSI</span><span>StorageClass</span><span>OpenEBS</span></div>
    </a>

    <a class="bento-card bento-card--observe" href="platform/prometheus/">
      <span class="bento-card__arrow">↗</span>
      <span class="bento-card__icon">
        <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="M3 12h4l2.5-6 4 12L16 12h5"/></svg>
      </span>
      <h3>可观测性</h3>
      <p>Prometheus 指标体系、Grafana 看板、Loki 日志与 ECK 日志检索，形成指标—日志—告警闭环。</p>
      <div class="bento-card__tags"><span>Prometheus</span><span>Loki</span><span>ECK</span></div>
    </a>

    <a class="bento-card bento-card--delivery" href="delivery/">
      <span class="bento-card__arrow">↗</span>
      <span class="bento-card__icon">
        <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="M6 3v12a3 3 0 0 0 3 3h6"/><circle cx="6" cy="18" r="2.5"/><circle cx="18" cy="6" r="2.5"/><path d="M9 6h6"/></svg>
      </span>
      <h3>交付与实战</h3>
      <p>Helm 打包、Jenkins 与 GitLab 流水线，最后用三个完整案例把前面的能力串起来。</p>
      <div class="bento-card__tags"><span>Helm</span><span>Jenkins</span><span>GitLab</span></div>
    </a>
  </div>
</section>

<section class="home-lab">
  <div class="home-lab__panel">
    <div class="home-lab__copy">
      <span class="home-kicker">Lab-Driven</span>
      <h2>每个章节<br>都是一次可复现的实验</h2>
      <p>不堆概念，也不只给命令。每篇文档都按「原理 → 清单 → 验证 → 排错 → 挑战」展开，你可以在自己的集群里完整走一遍。</p>
      <ul class="home-lab__list">
        <li>所有 YAML 均可直接复制，关键字段带注释</li>
        <li>给出预期输出，帮助你判断「到底成没成」</li>
        <li>覆盖高频故障：Pending、CrashLoopBackOff、DNS、PVC 绑定失败</li>
        <li>每章末尾有进阶挑战，验证你是否真的理解</li>
      </ul>
    </div>
    <div class="home-lab__visual">
      <div class="lab-step">
        <span class="lab-step__no">01</span>
        <div class="lab-step__body">
          <b>部署 · Apply</b>
          <span>用一份声明式清单创建对象，观察控制器如何把期望状态变成现实。</span>
        </div>
      </div>
      <div class="lab-step">
        <span class="lab-step__no">02</span>
        <div class="lab-step__body">
          <b>验证 · Verify</b>
          <span>组合 <code>get</code>、<code>describe</code>、<code>logs</code>、<code>exec</code> 建立证据链，而不是猜。</span>
        </div>
      </div>
      <div class="lab-step">
        <span class="lab-step__no">03</span>
        <div class="lab-step__body">
          <b>破坏 · Break</b>
          <span>删 Pod、断 DNS、打满 CPU、写错探针，亲手制造一次可观测的故障。</span>
        </div>
      </div>
      <div class="lab-step">
        <span class="lab-step__no">04</span>
        <div class="lab-step__body">
          <b>修复 · Recover</b>
          <span>对照排错表定位根因，再用回滚、扩容或恢复流程把系统拉回健康。</span>
        </div>
      </div>
    </div>
  </div>
</section>

<section class="home-cta-wrap">
  <div class="home-cta">
    <span class="home-kicker">Start Here</span>
    <h2>准备好接管一个集群了吗？</h2>
    <p>从环境预检开始，大约 30 分钟你就能拥有一个三节点实验集群。不需要云账号，也不需要付费控制台。</p>
    <div class="home-actions" style="margin-bottom:0">
      <a class="home-btn home-btn--primary" href="start/environment/">
        第一步：准备环境
        <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"><path d="M5 12h14M13 6l6 6-6 6"/></svg>
      </a>
      <a class="home-btn home-btn--ghost" href="start/cluster-install/">
        直接部署集群
      </a>
    </div>
  </div>
</section>

<footer class="home-footer">
  <div class="home-footer__inner">
    <div>
      <div class="home-footer__brand">
        <img src="assets/logo.svg" alt="K8s 学习手册">
        K8s 学习手册
      </div>
      <p>基于 iKubernetes / 马哥教育 learning-k8s 仓库重构的中文学习站。内容用于学习与实验，生产使用前请自行评估。</p>
    </div>
    <div>
      <h4>开始</h4>
      <a href="start/">学习路线</a>
      <a href="start/environment/">环境与工具</a>
      <a href="start/cluster-install/">集群部署</a>
      <a href="start/first-app/">第一个应用</a>
    </div>
    <div>
      <h4>核心</h4>
      <a href="core/">架构与对象</a>
      <a href="core/pod/">Pod 与容器</a>
      <a href="core/workloads/">工作负载</a>
      <a href="core/network/">服务与网络</a>
    </div>
    <div>
      <h4>平台</h4>
      <a href="platform/prometheus/">Prometheus</a>
      <a href="platform/logging/">日志与 ELK</a>
      <a href="platform/cni/">CNI 网络</a>
      <a href="appendix/troubleshooting/">排错手册</a>
    </div>
  </div>
  <div class="home-footer__bottom">
    <span>© 2026 K8s Learning Handbook · Built with MkDocs Material</span>
    <span>内容基于 learning-k8s · 实验前请备份数据</span>
  </div>
</footer>


