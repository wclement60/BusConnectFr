#!/usr/bin/env bash
# Met à jour les templates OTP Supabase (magic_link + recovery) pour Bus Connect.
set -euo pipefail

PROJECT_REF="${PROJECT_REF:-feemilcayxlszizvedii}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TEMPLATE_PATH="${SCRIPT_DIR}/../templates/recovery.html"

if [[ -z "${SUPABASE_ACCESS_TOKEN:-}" ]]; then
  echo "Erreur : définissez SUPABASE_ACCESS_TOKEN" >&2
  exit 1
fi

TEMPLATE_CONTENT="$(python3 -c 'import json, pathlib, sys; print(json.dumps(pathlib.Path(sys.argv[1]).read_text()))' "$TEMPLATE_PATH")"

curl -sS -X PATCH "https://api.supabase.com/v1/projects/${PROJECT_REF}/config/auth" \
  -H "Authorization: Bearer ${SUPABASE_ACCESS_TOKEN}" \
  -H "Content-Type: application/json" \
  -d "{
    \"site_url\": \"https://bus-connect.fr\",
    \"mailer_subjects_recovery\": \"Bus Connect — Votre code de réinitialisation\",
    \"mailer_templates_recovery_content\": ${TEMPLATE_CONTENT},
    \"mailer_subjects_magic_link\": \"Bus Connect — Votre code de réinitialisation\",
    \"mailer_templates_magic_link_content\": ${TEMPLATE_CONTENT}
  }" | python3 -c "import json,sys; d=json.load(sys.stdin); print('magic_link:', d.get('mailer_subjects_magic_link')); print('recovery:', d.get('mailer_subjects_recovery'))"

echo "Templates OTP mis à jour."
