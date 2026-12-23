WITH user_tables AS (
    SELECT
        c.oid,
        n.nspname AS schema_name,
        c.relname AS table_name,
        c.relreplident
    FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE c.relkind = 'r'
      AND n.nspname NOT IN ('pg_catalog', 'information_schema')
),
invalid_constraints AS (
    SELECT DISTINCT con.conrelid
    FROM pg_constraint con
    WHERE NOT con.convalidated
),
primary_keys AS (
    SELECT con.conrelid
    FROM pg_constraint con
    WHERE con.contype = 'p'
)
SELECT
    :'HOST' as vip,
    :'env' as environment,
    ut.schema_name,
    ut.table_name,
    (ic.conrelid IS NOT NULL) AS has_invalid_constraint,
    (pk.conrelid IS NULL)     AS no_primary_key,
    (pk.conrelid IS NULL AND ut.relreplident <> 'f') AS replication_risk,
    CASE
        WHEN ic.conrelid IS NOT NULL THEN
            format('ALTER TABLE %I.%I VALIDATE CONSTRAINT ALL;',
                   ut.schema_name, ut.table_name)
        ELSE NULL
    END AS fix_invalid_constraints,

    CASE
        WHEN pk.conrelid IS NULL AND ut.relreplident <> 'f' THEN
            format('ALTER TABLE %I.%I REPLICA IDENTITY FULL;',
                   ut.schema_name, ut.table_name)
        WHEN pk.conrelid IS NULL THEN
            format('-- Consider adding PRIMARY KEY on %I.%I',
                   ut.schema_name, ut.table_name)
        ELSE NULL
    END AS fix_replication_issue

FROM user_tables ut
LEFT JOIN invalid_constraints ic ON ic.conrelid = ut.oid
LEFT JOIN primary_keys pk        ON pk.conrelid = ut.oid
WHERE
      ic.conrelid IS NOT NULL
   OR pk.conrelid IS NULL
   OR (pk.conrelid IS NULL AND ut.relreplident <> 'f')
ORDER BY ut.schema_name, ut.table_name;