SELECT fix_query
FROM (
    SELECT 
        1 AS sort_order,
        'UPDATE ag_catalog.ag_label SET graph = ' || pn.oid || 
        ' WHERE graph = ' || ag.graphid || ';' AS fix_query
    FROM ag_catalog.ag_graph ag
    JOIN pg_namespace pn 
        ON pn.nspname = ag.namespace::text
    WHERE pn.oid != ag.graphid

    UNION ALL

    SELECT 
        2 AS sort_order,
        'UPDATE ag_catalog.ag_graph SET graphid = ' || pn.oid || 
        ' WHERE name = ''' || ag.name || ''';' AS fix_query
    FROM ag_catalog.ag_graph ag
    JOIN pg_namespace pn 
        ON pn.nspname = ag.namespace::text
    WHERE pn.oid != ag.graphid
) sub
ORDER BY sort_order;
