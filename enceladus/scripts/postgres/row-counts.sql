-- Exact row count of every table in the current database, one per line:
--   <schema>.<table> <count>
-- Used to check a restore: run it against the old and new database and
-- diff the output. Example (psql options give the plain format):
--   docker exec -i postgres psql -U postgres -d westwood -At -F ' ' \
--     < scripts/postgres/row-counts.sql
SELECT table_schema || '.' || table_name,
       (xpath('/row/c/text()', query_to_xml(
         format('SELECT count(*) AS c FROM %I.%I', table_schema, table_name),
         false, true, '')))[1]::text::bigint
FROM information_schema.tables
WHERE table_type = 'BASE TABLE'
  AND table_schema NOT IN ('pg_catalog', 'information_schema')
ORDER BY 1;
