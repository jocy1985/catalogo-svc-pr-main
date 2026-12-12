#!/usr/bin/env bash
# =============================================================================
# Pruebas de aceptacion sobre la imagen candidata   [EFT]
#
# Levantada la imagen como contenedor, verifica los criterios de aceptacion
# del catalogo desde el punto de vista de un cliente de la API. Si uno falla,
# el pipeline se detiene y la imagen NO se despliega.
#
# Uso: bash scripts/aceptacion.sh <url-base> [commit-esperado]
# =============================================================================
set -uo pipefail

BASE="${1:-http://localhost:8080}"
COMMIT="${2:-}"
FALLAS=0
TOTAL=0

criterio() {  # $1=descripcion $2=esperado $3=obtenido
  TOTAL=$((TOTAL + 1))
  if [[ "$2" == "$3" ]]; then
    echo "| OK | $1 | $3 |" >> aceptacion.md; echo "[OK]    $1 ($3)"
  else
    FALLAS=$((FALLAS + 1))
    echo "| FALLA | $1 | esperado $2, obtenido $3 |" >> aceptacion.md; echo "::error::$1: esperado $2, obtenido $3"
  fi
}
estado() {  # $1=metodo $2=ruta [$3=json]
  if [[ -n "${3:-}" ]]; then
    curl -s -o /tmp/cuerpo.json -w '%{http_code}' -X "$1" "$BASE$2" -H "Content-Type: application/json" -d "$3"
  else
    curl -s -o /tmp/cuerpo.json -w '%{http_code}' -X "$1" "$BASE$2"
  fi
}

echo "Esperando que la aplicacion arranque..."
for _ in $(seq 1 60); do
  curl -fs -o /dev/null "$BASE/actuator/health" && break
  sleep 2
done

{
  echo "## Pruebas de aceptación (imagen candidata)"
  echo ""
  echo "| Resultado | Criterio | Detalle |"
  echo "|---|---|---|"
} > aceptacion.md

criterio "El servicio informa estado UP" "UP" "$(curl -fs "$BASE/actuator/health" | jq -r .status 2>/dev/null || echo sin_respuesta)"
criterio "Listar productos responde 200" "200" "$(estado GET /api/productos)"
criterio "Crear un producto valido responde 201" "201" "$(estado POST /api/productos '{"nombre":"Caja aceptacion","marca":"SubBox","precio":12990}')"
ID=$(jq -r '.id // empty' /tmp/cuerpo.json 2>/dev/null)
criterio "El producto creado tiene id" "si" "$([[ -n "$ID" ]] && echo si || echo no)"
criterio "Obtener el producto creado responde 200" "200" "$(estado GET "/api/productos/${ID:-0}")"
criterio "El producto guarda el nombre enviado" "Caja aceptacion" "$(jq -r '.nombre // empty' /tmp/cuerpo.json 2>/dev/null)"
criterio "Actualizar el producto responde 200" "200" "$(estado PUT "/api/productos/${ID:-0}" '{"nombre":"Caja editada","marca":"SubBox","precio":13990}')"
criterio "Crear sin nombre es rechazado (400)" "400" "$(estado POST /api/productos '{"marca":"SubBox"}')"
criterio "El cliente no puede fijar el id (DTO)" "no" "$(estado POST /api/productos '{"id":999,"nombre":"Intento"}' > /dev/null; [[ "$(jq -r '.id' /tmp/cuerpo.json 2>/dev/null)" == "999" ]] && echo si || echo no)"
criterio "Producto inexistente responde 404" "404" "$(estado GET /api/productos/999999)"
criterio "Eliminar el producto responde 204" "204" "$(estado DELETE "/api/productos/${ID:-0}")"
criterio "El producto eliminado ya no existe (404)" "404" "$(estado GET "/api/productos/${ID:-0}")"
if [[ -n "$COMMIT" ]]; then
  criterio "La imagen reporta el commit que se probo" "$COMMIT" "$(curl -fs "$BASE/actuator/info" | jq -r '.app.commit // empty' 2>/dev/null)"
fi

echo "" >> aceptacion.md
echo "**${TOTAL} criterios, ${FALLAS} fallidos.**" >> aceptacion.md
if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then cat aceptacion.md >> "$GITHUB_STEP_SUMMARY"; fi

if [[ "$FALLAS" -gt 0 ]]; then
  echo "Aceptacion FALLIDA: ${FALLAS} de ${TOTAL} criterios. No se despliega."
  exit 1
fi
echo "Aceptacion OK: ${TOTAL} criterios cumplidos."
