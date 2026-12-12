# =============================================================================
# Politicas de revision y aprobacion en GitHub   [EP3 IE5 / EFT]
# Ejecutar UNA vez desde PowerShell, en la carpeta del repo:
#     powershell -ExecutionPolicy Bypass -File scripts/proteger-ramas.ps1
# Requiere gh autenticado con la cuenta duena del repositorio.
#
# 1. main y develop: solo por pull request, checks del pipeline obligatorios,
#    conversaciones resueltas, sin force-push ni borrado.
# 2. Environment "produccion": el deploy a produccion espera la APROBACION
#    manual de la responsable (revision humana antes de produccion).
# 3. Environment "desarrollo": despliega solo, sin aprobacion.
# =============================================================================
$repo = gh repo view --json nameWithOwner --jq .nameWithOwner
$checks = @(
  "Pruebas (JUnit + Cucumber + JaCoCo)",
  "SonarQube Cloud (Quality Gate)",
  "Imagen Docker (build + Trivy + GHCR)",
  "Pruebas de aceptación (contenedor)",
  "Orquestación Kubernetes (kind)",
  "Cumplimiento (Gitleaks + Trivy config + auditoria)",
  "Observabilidad (Prometheus + Grafana + alertas)"
)
$lista = ($checks | ForEach-Object { '"' + $_ + '"' }) -join ","
$proteccion = @"
{
  "required_status_checks": { "strict": false, "contexts": [ $lista ] },
  "enforce_admins": false,
  "required_pull_request_reviews": { "required_approving_review_count": 0, "dismiss_stale_reviews": true },
  "restrictions": null,
  "allow_force_pushes": false,
  "allow_deletions": false,
  "required_conversation_resolution": true
}
"@
$archivo = Join-Path $env:TEMP "proteccion-ramas.json"
[IO.File]::WriteAllText($archivo, $proteccion)
foreach ($rama in @("main", "develop")) {
  Write-Host "Protegiendo $rama ..."
  gh api -X PUT "repos/$repo/branches/$rama/protection" --input $archivo | Out-Null
  gh api "repos/$repo/branches/$rama/protection" --jq "{rama: `"$rama`", checks: (.required_status_checks.contexts | length), force_push: .allow_force_pushes.enabled}"
}

$miId = gh api user --jq .id
$prod = "{ `"reviewers`": [ { `"type`": `"User`", `"id`": $miId } ], `"deployment_branch_policy`": { `"protected_branches`": true, `"custom_branch_policies`": false } }"
[IO.File]::WriteAllText($archivo, $prod)
Write-Host "Environment produccion: requiere aprobacion manual ..."
gh api -X PUT "repos/$repo/environments/produccion" --input $archivo | Out-Null
[IO.File]::WriteAllText($archivo, "{}")
gh api -X PUT "repos/$repo/environments/desarrollo" --input $archivo | Out-Null
gh api "repos/$repo/environments" --jq ".environments[] | {nombre: .name, reglas: [.protection_rules[].type]}"
Remove-Item $archivo
