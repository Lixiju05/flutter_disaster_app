# DRAFT: build only after approval for network/image acquisition; no cloud deploy.
# SDK must satisfy admin_server/pubspec.yaml (currently ^3.11.1).
FROM dart:3.11.1 AS build
WORKDIR /app
COPY admin_server/pubspec.yaml admin_server/pubspec.lock ./
RUN dart pub get --enforce-lockfile
COPY admin_server/lib ./lib
COPY admin_server/bin/admin_server.dart admin_server/bin/firebase_deployment_server.dart ./bin/
RUN dart compile exe bin/firebase_deployment_server.dart -o /app/server
FROM scratch
COPY --from=build /runtime/ /
COPY --from=build /app/server /app/server
USER 65532:65532
ENV PORT=8080 DEPLOYMENT_CONTAINER=true
EXPOSE 8080
# Cloud Run HTTP startup/liveness probes: /readyz and /healthz.
# No shell/curl or persistent business storage in the runtime image.
ENTRYPOINT ["/app/server"]
