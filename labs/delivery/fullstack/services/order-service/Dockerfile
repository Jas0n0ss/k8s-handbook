# syntax=docker/dockerfile:1.7
FROM curlimages/curl:8.12.1 AS agent
ARG OTEL_AGENT_VERSION=2.15.0
RUN curl -fsSL -o /tmp/opentelemetry-javaagent.jar \
    https://github.com/open-telemetry/opentelemetry-java-instrumentation/releases/download/v${OTEL_AGENT_VERSION}/opentelemetry-javaagent.jar

FROM maven:3.9-eclipse-temurin-21 AS build
WORKDIR /src
COPY pom.xml .
RUN mvn -B -q -DskipTests dependency:go-offline
COPY src ./src
RUN mvn -B -q -DskipTests package

FROM eclipse-temurin:21-jre-jammy

RUN groupadd --gid 10001 shop \
    && useradd --uid 10001 --gid shop --shell /usr/sbin/nologin --no-create-home shop \
    && mkdir -p /otel && chown 10001:10001 /otel

COPY --from=agent /tmp/opentelemetry-javaagent.jar /otel/opentelemetry-javaagent.jar

WORKDIR /app
COPY --from=build /src/target/order-service.jar /app/app.jar

USER 10001
EXPOSE 8080
ENV JAVA_TOOL_OPTIONS="-javaagent:/otel/opentelemetry-javaagent.jar"
ENTRYPOINT ["java", "-XX:MaxRAMPercentage=75", "-XX:+UseG1GC", "-jar", "/app/app.jar"]
