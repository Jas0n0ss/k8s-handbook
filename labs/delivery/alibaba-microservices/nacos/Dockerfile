# 不依赖 Docker Hub 上的 nacos/nacos-server 镜像：
# 从 GitHub Release 下载官方发行包，在本机重新构建镜像。
FROM eclipse-temurin:8-jre-jammy

ARG NACOS_VERSION=2.4.3

RUN apt-get update \
 && apt-get install -y --no-install-recommends curl tar \
 && rm -rf /var/lib/apt/lists/*

RUN curl -fsSL -o /tmp/nacos.tar.gz \
      "https://github.com/alibaba/nacos/releases/download/${NACOS_VERSION}/nacos-server-${NACOS_VERSION}.tar.gz" \
 && tar -xzf /tmp/nacos.tar.gz -C /opt \
 && rm -f /tmp/nacos.tar.gz

WORKDIR /opt/nacos
EXPOSE 8848 9848 9849

# 直接前台运行，避免 startup.sh 把进程放后台导致容器退出
ENTRYPOINT ["java", "-Xms512m", "-Xmx512m", "-Dnacos.standalone=true", "-Dnacos.home=/opt/nacos", \
            "-jar", "/opt/nacos/target/nacos-server.jar", \
            "--spring.config.additional-location=file:/opt/nacos/conf/"]
