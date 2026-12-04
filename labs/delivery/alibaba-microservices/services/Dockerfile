# syntax=docker/dockerfile:1.6
# 一个 Dockerfile 构建四个服务：--build-arg SERVICE=product-service
ARG SERVICE
FROM maven:3.9-eclipse-temurin-17 AS build
ARG SERVICE
WORKDIR /workspace

# 先复制 POM，利用 Docker 层缓存；源码变更时不必重新解析依赖
COPY pom.xml .
COPY demo-api/pom.xml demo-api/
COPY product-service/pom.xml product-service/
COPY cart-service/pom.xml cart-service/
COPY checkout-service/pom.xml checkout-service/
COPY frontend/pom.xml frontend/

COPY . .

RUN --mount=type=cache,target=/root/.m2 \
    mvn -q -B -DskipTests -pl "${SERVICE}" -am package \
 && cp "${SERVICE}"/target/*.jar /tmp/app.jar

FROM eclipse-temurin:17-jre
WORKDIR /app
COPY --from=build /tmp/app.jar /app/app.jar
EXPOSE 8080
ENTRYPOINT ["java", "-XX:MaxRAMPercentage=75", "-Djava.security.egd=file:/dev/./urandom", "-jar", "/app/app.jar"]
