SELECT
    current_database() as dbname,
    ((
                COUNT(*) FILTER (WHERE owned) +
                COUNT(*) FILTER (WHERE NOT owned)
        ) > 0 ) as is_seq_used
FROM (
    SELECT s.oid,
           EXISTS (
             SELECT 1 FROM pg_depend d
             WHERE d.objid = s.oid AND d.deptype = 'a'
           ) AS owned
    FROM pg_class s
    WHERE s.relkind = 'S'
) x;