# Sync Cityway schedule (optionnel)

Sync mapping Cityway → tables TUM pour les réseaux avec
`agency.schedule_source = 'cityway'`.

**Aucun réseau n’est en `cityway` pour l’instant** (AXO en GTFS).
La function reste déployable pour un futur réseau.

```bash
curl -X POST "$SUPABASE_URL/functions/v1/sync-cityway-schedule" \
  -H "Authorization: Bearer $SB_SERVICE_KEY" \
  -H "Content-Type: application/json" \
  -d '{"network_id":"AXO"}'
```

Prérequis : `agency.schedule_source = 'cityway'` + `network_code` + `cityway_base_url`.
