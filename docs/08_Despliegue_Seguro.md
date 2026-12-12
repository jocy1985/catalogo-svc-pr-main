# 08 — Despliegue seguro y continuo (EFT)

> Documento técnico del examen final. Redactado con apoyo de IA (Claude, Anthropic) y
> revisado por la autora.

## 1. Pruebas unitarias en contenedores

El job `pruebas` corre dentro del contenedor `maven:3.9-eclipse-temurin-21` (clave `container:`
del job). Es la misma base que usa la etapa de build del `Dockerfile`, así que las pruebas se
ejecutan en el mismo entorno en el que se compila la imagen, sin depender de lo que tenga
instalado la máquina del runner.

## 2. Publicación en Docker Hub

El job `imagen` publica la imagen aprobada por Trivy en **dos registros**:

| Registro | Imagen | Para qué |
|---|---|---|
| GitHub Container Registry | `ghcr.io/jocy1985/catalogo-svc-pr-main:sha-<commit>` | la usa el deploy (misma imagen que se probó) |
| Docker Hub | `docker.io/<usuario>/catalogo-svc:sha-<commit>` y `:<versión>` | distribución pública |

Solo se publica en `push` (no en PRs) y solo si existen los secrets `DOCKERHUB_USERNAME` y
`DOCKERHUB_TOKEN` (token de acceso de Docker Hub, nunca la contraseña).

## 3. Pruebas de aceptación previas al despliegue

El job `aceptacion` levanta la **imagen candidata** como contenedor y verifica 13 criterios
desde el punto de vista de un cliente de la API (`scripts/aceptacion.sh`): estado UP, listar,
crear, leer, actualizar, validación (400), protección del `id` (DTO), 404, eliminar y que la
imagen reporte el commit probado. El `deploy` depende de este job: si un criterio falla, no se
despliega.

## 4. Kubernetes + Istio (service mesh)

En el job `orquestacion-k8s`:

1. Se descarga `istioctl` en versión fija (1.27.0) y se **verifica su SHA-256** antes de usarlo.
2. `istioctl install --set profile=minimal` instala el plano de control (`istiod`).
3. El namespace `catalogo` tiene la etiqueta `istio-injection: enabled`: Istio agrega un
   **sidecar Envoy** a cada pod del microservicio (plano de datos).
4. Se aplican las políticas de `k8s/istio/`:

| Archivo | Qué hace | Por qué |
|---|---|---|
| `peer-authentication.yaml` | mTLS **STRICT** en el namespace | todo el tráfico entre servicios va cifrado y autenticado con certificados que Istio emite y rota solo |
| `destination-rule.yaml` | mTLS `ISTIO_MUTUAL`, balanceo `LEAST_REQUEST`, *outlier detection* | si una réplica responde 5 errores 5xx seguidos, sale de rotación 60 s |
| `virtual-service.yaml` | timeout 5 s y 3 reintentos ante 5xx o fallas de conexión | resiliencia sin cambiar el código |

5. El pipeline **verifica** que cada pod tenga el sidecar `istio-proxy` y que mTLS esté en
   `STRICT`; si no, falla. `istioctl proxy-status` muestra que los proxies están sincronizados.

`runAsNonRoot` se movió del pod al contenedor de la app: el *init container* de Istio necesita
root solo para configurar la red del sidecar; la aplicación sigue corriendo sin root.

## 5. Monitoreo con AWS CloudWatch

Al final del `deploy` (`scripts/cloudwatch.sh`), con las credenciales del **AWS Academy Learner
Lab** (región `us-east-1`):

| Recurso | Nombre | Contenido |
|---|---|---|
| Métricas | namespace `CatalogoSubBox`, dimensión `Ambiente` | `HealthOK`, `ReplicasActivas`, `LatenciaMs`, `ErroresEnLogs`, `DuracionDeploySeg` |
| Logs | grupo `/catalogo-subbox/<ambiente>`, un stream por ejecución | logs del despliegue (retención 7 días) |
| Alarma | `catalogo-<ambiente>-caido` | se activa si `HealthOK < 1` |
| Dashboard | `CatalogoSubBox` | 5 gráficos, desarrollo y producción juntos |

Las credenciales del Learner Lab duran unas 4 horas: si vencieron, el paso avisa y no bloquea
el despliegue (el monitoreo informa; los gates de calidad y seguridad son los que bloquean).
Prometheus/Grafana (EP3) siguen midiendo dentro del cluster; CloudWatch centraliza el monitoreo
de los ambientes en la nube de AWS.

## 6. Políticas de revisión y aprobación en GitHub

`scripts/proteger-ramas.ps1` configura:

- **Protección de `main` y `develop`:** solo por pull request, 7 checks obligatorios del
  pipeline, conversaciones resueltas, sin force-push ni borrado.
- **Environment `produccion` con aprobación manual:** el deploy a producción se detiene hasta
  que la responsable lo aprueba en *Actions → Review deployments*.
- **`CODEOWNERS`:** define quién revisa cada cambio.

> Limitación declarada: al ser un trabajo individual, GitHub no permite aprobar el propio PR,
> por eso el número de aprobaciones de PR es 0 y la revisión humana obligatoria está en la
> aprobación del ambiente de producción.
