-- Read-only production preflight. Contains no user rows or webhook secrets.
BEGIN READ ONLY;
SET LOCAL statement_timeout = '15s';
SELECT source.relname AS source_table, c.conname AS constraint_name,
       target.relname AS referenced_table, pg_get_constraintdef(c.oid) AS definition,
       c.convalidated AS validated
FROM pg_constraint c
JOIN pg_class source ON source.oid=c.conrelid
JOIN pg_namespace sn ON sn.oid=source.relnamespace
JOIN pg_class target ON target.oid=c.confrelid
WHERE c.contype='f' AND sn.nspname='public'
  AND (source.relname IN ('favorite_lines','favorite_stops','favorite_trips','cancelled_trips','delayed_trips','manual_stop_suppressions','user_notifications','admin_trip_live_gps')
       OR target.relname IN ('trips','routes','stops','stop_times','agency','calendar','calendar_dates'))
ORDER BY source.relname,c.conname;
SELECT c.relname AS table_name,c.relrowsecurity AS rls_enabled,c.relforcerowsecurity AS rls_forced
FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
WHERE n.nspname='public' AND c.relname IN ('favorite_lines','favorite_stops','favorite_trips','cancelled_trips','delayed_trips','manual_stop_suppressions','user_notifications','admin_trip_live_gps')
ORDER BY c.relname;
SELECT tablename,policyname,roles,cmd,qual,with_check FROM pg_policies
WHERE schemaname='public' AND tablename IN ('favorite_lines','favorite_stops','favorite_trips','cancelled_trips','delayed_trips','manual_stop_suppressions','user_notifications','admin_trip_live_gps')
ORDER BY tablename,policyname;
-- Check-based dependencies and user triggers may enforce a legacy GTFS lookup
-- without a foreign key. Only expose routine names, not HTTP arguments/secrets.
SELECT c.relname AS table_name,t.tgname,p.proname
FROM pg_trigger t JOIN pg_class c ON c.oid=t.tgrelid
JOIN pg_proc p ON p.oid=t.tgfoid JOIN pg_namespace n ON n.oid=c.relnamespace
WHERE NOT t.tgisinternal AND n.nspname='public'
AND c.relname IN ('favorite_lines','favorite_stops','favorite_trips','cancelled_trips','delayed_trips','manual_stop_suppressions','user_notifications','admin_trip_live_gps')
ORDER BY c.relname,t.tgname;
COMMIT;
