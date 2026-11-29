-- ============================================================================
-- gp-data-map: Table Analysis (Main Entry Point)
-- Platform: Greenplum 6 / PostgreSQL 9.4.26
-- ============================================================================
-- Analyzes a table and returns comprehensive statistics for each column.
-- Usage: SELECT * FROM gpdm_analyze_table('schema_name', 'table_name');
-- ============================================================================

CREATE OR REPLACE FUNCTION gpdm_analyze_table(
    p_schema text,
    p_table  text
) RETURNS TABLE (
    -- Column identity
    col_name          text,
    col_idx           integer,
    col_type          text,
    col_full_type     text,
    col_nullable      boolean,
    col_is_identity   boolean,

    -- Null analysis
    total_rows        bigint,
    null_count        bigint,
    null_pct          numeric,
    non_null_count    bigint,

    -- Cardinality
    distinct_count    bigint,
    cardinality_ratio numeric,  -- distinct / non_null

    -- Text-specific stats
    text_min_len      integer,
    text_max_len      integer,
    text_avg_len      numeric,
    text_median_len   integer,
    text_min_val      text,
    text_max_val      text,

    -- Numeric-specific stats
    num_min           numeric,
    num_max           numeric,
    num_avg           numeric,
    num_median        numeric,
    num_stddev        numeric,

    -- Date-specific stats
    date_min          timestamp,
    date_max          timestamp,
    date_median       timestamp,

    -- Boolean-specific stats
    bool_true_count   bigint,
    bool_false_count  bigint,
    bool_true_pct     numeric,
    bool_false_pct    numeric,

    -- Format detection (top format found)
    primary_format    text,
    format_ratio      numeric,

    -- Top value
    top_value         text,
    top_value_count   bigint,
    top_value_pct     numeric

) AS $$
DECLARE
    rec    record;
    q_col  text;
    v_total bigint;
    v_fmt  record;
BEGIN
    -- Get total rows
    EXECUTE format('SELECT count(*) FROM %I.%I', p_schema, p_table) INTO v_total;

    FOR rec IN
        SELECT
            a.attname        AS col_name,
            (a.attnum)::integer AS col_idx,
            pg_catalog.format_type(a.atttypid, a.atttypmod) AS col_full_type,
            CASE WHEN a.attnotnull THEN false ELSE true END AS col_nullable,
            false AS col_is_identity,  -- identity columns not supported in PG 9.4
            CASE
                WHEN a.atttypid = 'text'::regtype OR a.atttypid = 'varchar'::regtype
                     OR a.atttypid = 'char'::regtype OR a.atttypid = 'bpchar'::regtype
                     OR a.atttypid = 'citext'::regtype
                    THEN 'text'
                WHEN a.atttypid = 'integer'::regtype OR a.atttypid = 'bigint'::regtype
                     OR a.atttypid = 'smallint'::regtype OR a.atttypid = 'numeric'::regtype
                     OR a.atttypid = 'real'::regtype OR a.atttypid = 'double precision'::regtype
                     OR a.atttypid = 'decimal'::regtype
                    THEN 'numeric'
                WHEN a.atttypid = 'date'::regtype OR a.atttypid = 'timestamp'::regtype
                     OR a.atttypid = 'timestamptz'::regtype OR a.atttypid = 'time'::regtype
                    THEN 'date'
                WHEN a.atttypid = 'boolean'::regtype
                    THEN 'boolean'
                WHEN a.atttypid = 'uuid'::regtype
                    THEN 'uuid'
                ELSE 'other'
            END AS col_type
        FROM pg_catalog.pg_class c
        JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
        JOIN pg_catalog.pg_attribute a ON a.attrelid = c.oid
        WHERE n.nspname = p_schema
          AND c.relname = p_table
          AND a.attnum > 0
          AND NOT a.attisdropped
        ORDER BY a.attnum
    LOOP
        q_col := quote_ident(rec.col_name);

        -- Null count
        null_count := _gpdm_null_count(p_schema, p_table, rec.col_name);
        null_pct   := round((null_count::numeric / nullif(v_total, 0)) * 100, 4);
        non_null_count := v_total - null_count;

        -- Distinct count
        distinct_count := _gpdm_distinct_count(p_schema, p_table, rec.col_name);
        cardinality_ratio := round((distinct_count::numeric / nullif(non_null_count, 0)) * 100, 4);

        -- Text stats
        IF rec.col_type = 'text' THEN
            SELECT * INTO text_min_len, text_max_len, text_avg_len, text_median_len, text_min_val, text_max_val
            FROM _gpdm_text_stats(p_schema, p_table, rec.col_name);
        END IF;

        -- Numeric stats
        IF rec.col_type = 'numeric' THEN
            EXECUTE format(
                $q$SELECT min(%1$I)::numeric, max(%1$I)::numeric,
                       avg(%1$I)::numeric,
                       stddev_samp(%1$I::numeric)
                FROM %2$I.%3$I WHERE %1$I IS NOT NULL$q$,
                q_col, p_schema, p_table
            ) INTO num_min, num_max, num_avg, num_stddev;
            num_median := _gpdm_median_numeric(p_schema, p_table, rec.col_name);
        END IF;

        -- Date stats
        IF rec.col_type = 'date' THEN
            EXECUTE format(
                $q$SELECT min(%1$I), max(%1$I)
                FROM %2$I.%3$I WHERE %1$I IS NOT NULL$q$,
                q_col, p_schema, p_table
            ) INTO date_min, date_max;
            date_median := _gpdm_median_timestamp(p_schema, p_table, rec.col_name);
        END IF;

        -- Boolean stats
        IF rec.col_type = 'boolean' THEN
            SELECT * INTO bool_true_count, bool_false_count, bool_true_pct, bool_false_pct
            FROM _gpdm_bool_stats(p_schema, p_table, rec.col_name);
        END IF;

        -- Format detection
        primary_format := NULL;
        format_ratio   := NULL;
        FOR v_fmt IN
            SELECT format_name, match_ratio
            FROM gpdm_detect_formats(p_schema, p_table, rec.col_name)
            ORDER BY match_ratio DESC
            LIMIT 1
        LOOP
            primary_format := v_fmt.format_name;
            format_ratio   := v_fmt.match_ratio;
        END LOOP;

        -- Top value
        EXECUTE format(
            $q$SELECT %1$I::text AS val, count(*)::bigint AS cnt,
                   round((count(*)::numeric / NULLIF(%5$s, 0)) * 100, 4) AS pct
            FROM %2$I.%3$I WHERE %1$I IS NOT NULL
            GROUP BY %1$I ORDER BY count(*) DESC LIMIT 1$q$,
            q_col, p_schema, p_table, q_col, v_total
        ) INTO top_value, top_value_count, top_value_pct;

        total_rows := v_total;

        RETURN NEXT;

        -- Reset per-column outputs
        text_min_len := NULL; text_max_len := NULL; text_avg_len := NULL;
        text_median_len := NULL; text_min_val := NULL; text_max_val := NULL;
        num_min := NULL; num_max := NULL; num_avg := NULL; num_median := NULL; num_stddev := NULL;
        date_min := NULL; date_max := NULL; date_median := NULL;
        bool_true_count := NULL; bool_false_count := NULL; bool_true_pct := NULL; bool_false_pct := NULL;
        primary_format := NULL; format_ratio := NULL;
        top_value := NULL; top_value_count := NULL; top_value_pct := NULL;
    END LOOP;
END;
$$ LANGUAGE plpgsql STABLE;
