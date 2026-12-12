#!/usr/bin/env bash
# =============================================================================
# Monitoreo en AWS CloudWatch   [EFT]
#
# Se ejecuta al final del job "deploy", con el entorno ya levantado. Envia a
# CloudWatch (cuenta de AWS Academy, region us-east-1):
#   - Metricas  (namespace CatalogoSubBox, dimension Ambiente)
#   - Logs      (grupo /catalogo-subbox/<ambiente>, un stream por ejecucion)
#   - Alarma    catalogo-<ambiente>-caido  (HealthOK < 1)
#   - Dashboard CatalogoSubBox
# Si las credenciales vencieron, avisa pero no bloquea: el monitoreo informa,
# los gates de calidad y seguridad son los que bloquean.
# =============================================================================
set -uo pipefail

AMB="${AMBIENTE:-desarrollo}"
NS="CatalogoSubBox"
BASE="http://localhost:8080"
REGION="${AWS_DEFAULT_REGION:-us-east-1}"
avisar() { echo "::warning::CloudWatch: $1"; }

if ! aws sts get-caller-identity > /dev/null 2>&1; then
  avisar "credenciales de AWS invalidas o vencidas (reiniciar el Learner Lab y actualizar los secrets)."
  exit 0
fi

# --- Metricas del despliegue ------------------------------------------------
HEALTH=0
curl -fs "$BASE/actuator/health" | grep -q '"status":"UP"' && HEALTH=1
LAT_MS=$(curl -s -o /dev/null -w '%{time_total}' "$BASE/api/productos" | awk '{printf "%d", $1 * 1000}')
REPLICAS=$(docker compose ps -q catalogo-svc | wc -l)
ERRORES_LOG=$(docker compose logs --no-color catalogo-svc 2>/dev/null | grep -c ' ERROR ' || true)
DEPLOY_SEG=$(( $(date +%s) - ${INICIO_DEPLOY:-$(date +%s)} ))

DIM="Name=Ambiente,Value=${AMB}"
aws cloudwatch put-metric-data --namespace "$NS" --metric-data \
  "MetricName=HealthOK,Value=${HEALTH},Unit=Count,Dimensions=[{${DIM}}]" \
  "MetricName=ReplicasActivas,Value=${REPLICAS},Unit=Count,Dimensions=[{${DIM}}]" \
  "MetricName=LatenciaMs,Value=${LAT_MS},Unit=Milliseconds,Dimensions=[{${DIM}}]" \
  "MetricName=ErroresEnLogs,Value=${ERRORES_LOG},Unit=Count,Dimensions=[{${DIM}}]" \
  "MetricName=DuracionDeploySeg,Value=${DEPLOY_SEG},Unit=Seconds,Dimensions=[{${DIM}}]" \
  || avisar "no se pudieron enviar las metricas"

# --- Logs del despliegue ------------------------------------------------------
GRUPO="/catalogo-subbox/${AMB}"
STREAM="run-${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-1}"
aws logs create-log-group --log-group-name "$GRUPO" > /dev/null 2>&1 || true
aws logs put-retention-policy --log-group-name "$GRUPO" --retention-in-days 7 > /dev/null 2>&1 || true
aws logs create-log-stream --log-group-name "$GRUPO" --log-stream-name "$STREAM" > /dev/null 2>&1 || true
AHORA=$(date +%s%3N)
{
  echo "deploy commit=${GITHUB_SHA:-local} ambiente=${AMB} replicas=${REPLICAS} health=${HEALTH}"
  docker compose logs --no-color --tail 150 catalogo-svc 2>/dev/null
} | jq -R -s --argjson t "$AHORA" 'split("\n") | map(select(length > 0)) | map({timestamp: $t, message: .[0:4000]})' > /tmp/eventos.json
aws logs put-log-events --log-group-name "$GRUPO" --log-stream-name "$STREAM" \
  --log-events file:///tmp/eventos.json > /dev/null || avisar "no se pudieron enviar los logs"

# --- Alarma: servicio caido ----------------------------------------------------
aws cloudwatch put-metric-alarm --alarm-name "catalogo-${AMB}-caido" \
  --alarm-description "El health check del catalogo no responde UP" \
  --namespace "$NS" --metric-name HealthOK --dimensions "$DIM" \
  --statistic Minimum --period 300 --evaluation-periods 1 \
  --threshold 1 --comparison-operator LessThanThreshold --treat-missing-data notBreaching \
  || avisar "no se pudo crear la alarma"

# --- Dashboard -------------------------------------------------------------------
widget() {  # $1=titulo $2=metrica $3=x $4=y
  printf '{"type":"metric","x":%s,"y":%s,"width":8,"height":6,"properties":{"title":"%s","region":"%s","view":"timeSeries","stat":"Average","period":60,"metrics":[["%s","%s","Ambiente","desarrollo"],["%s","%s","Ambiente","produccion"]]}}' \
    "$3" "$4" "$1" "$REGION" "$NS" "$2" "$NS" "$2"
}
CUERPO="{\"widgets\":[$(widget 'Disponibilidad (HealthOK)' HealthOK 0 0),$(widget 'Replicas activas' ReplicasActivas 8 0),$(widget 'Latencia (ms)' LatenciaMs 16 0),$(widget 'Errores en logs' ErroresEnLogs 0 6),$(widget 'Duracion del deploy (s)' DuracionDeploySeg 8 6)]}"
aws cloudwatch put-dashboard --dashboard-name "$NS" --dashboard-body "$CUERPO" > /dev/null \
  || avisar "no se pudo crear el dashboard"

URL="https://${REGION}.console.aws.amazon.com/cloudwatch/home?region=${REGION}#dashboards/dashboard/${NS}"
{
  echo "## AWS CloudWatch — ambiente \`${AMB}\`"
  echo "| Métrica | Valor |"
  echo "|---|---|"
  echo "| HealthOK | ${HEALTH} |"
  echo "| Réplicas activas | ${REPLICAS} |"
  echo "| Latencia (ms) | ${LAT_MS} |"
  echo "| Errores en logs | ${ERRORES_LOG} |"
  echo "| Duración del deploy (s) | ${DEPLOY_SEG} |"
  echo ""
  echo "Logs: \`${GRUPO}\` / \`${STREAM}\` · Alarma: \`catalogo-${AMB}-caido\` · [Dashboard](${URL})"
} >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
echo "CloudWatch OK: metricas, logs, alarma y dashboard enviados (${AMB})."
