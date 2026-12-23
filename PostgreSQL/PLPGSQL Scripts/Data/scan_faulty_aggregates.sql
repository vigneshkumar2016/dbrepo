SELECT split_part(current_setting('server_version'), '.', 1) AS PGVERSION,
        current_database() as dbname, 'aggregate' AS objkind,
       p.oid::regprocedure::text AS objname
FROM pg_proc AS p
JOIN pg_aggregate AS a ON a.aggfnoid=p.oid
JOIN pg_proc AS transfn ON transfn.oid=a.aggtransfn
WHERE p.oid >= 16384
  AND a.aggtransfn = ANY(ARRAY['array_append(anyarray,anyelement)',
        'array_cat(anyarray,anyarray)',
        'array_prepend(anyelement,anyarray)',
        'array_remove(anyarray,anyelement)',
        'array_replace(anyarray,anyelement,anyelement)',
        'array_position(anyarray,anyelement)',
        'array_position(anyarray,anyelement,integer)',
        'array_positions(anyarray,anyelement)',
        'width_bucket(anyelement,anyarray)']::regprocedure[]);