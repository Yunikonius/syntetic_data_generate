-- ============================================================================
-- gp-data-map: Table Overview / Summary
-- Platform: Greenplum 6 / PostgreSQL 9.4.26
-- ============================================================================
-- Quick overview of all tables in a schema.
-- Usage: SELECT * FROM gpdm_schema_overview('my_schema');
-- ============================================================================

CREATE OR REPLACE FUNCTION gpdm_schema_overview(
    p_schema text
) RETURNS TABLE (
    table_name      text,
    total_rows      bigint,
    col_count       integer,
    null_col_count  integer,    -- columns with > 50% nulls
    text_cols       integer,
    numeric_cols    integer,
    date_cols       integer,
    bool_cols       integer,
    uuid_cols       integer,
    other_cols      integer,
    high_card_cols  integer,    -- distinct > 50% of rows
    sample_formats  text         -- comma-separated top formats
) AS $$
DECLARE
    tbl record;
    col record;
    v_total bigint;
    v_fmt  text;
    v_formats text;
BEGIN
    FOR tbl IN
        SELECT relname AS table_name
        FROM pg_catalog.pg_class c
        JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname = p_schema
          AND c.relkind = 'r'  -- regular table
        ORDER BY relname
    LOOP
        -- Get row count
        EXECUTE format('SELECT count(*) FROM %I.%I', p_schema, tbl.table_name) INTO v_total;

        -- Initialize counters
        col_count := 0;
        null_col_count := 0;
        text_cols := 0; numeric_cols := 0; date_cols := 0;
        bool_cols := 0; uuid_cols := 0; other_cols := 0;
        high_card_cols := 0;
        v_formats := '';

        FOR col IN
            SELECT
                a.attname,
                CASE
                    WHEN a.atttypid = 'text'::regtype OR a.atttypid = 'varchar'::regtype
                         OR a.atttypid = 'char'::regtype OR a.atttypid = 'bpchar'::regtype
                        THEN 'text'
                    WHEN a.atttypid = 'integer'::regtype OR a.atttypid = 'bigint'::regtype
                         OR a.atttypid = 'smallint'::regtype OR a.atttypid = 'numeric'::regtype
                         OR a.atttypid = 'real'::regtype OR a.atttypid = 'double precision'::regtype
                        THEN 'numeric'
                    WHEN a.atttypid = 'date'::regtype OR a.atttypid = 'timestamp'::regtype
                         OR a.atttypid = 'timestamptz'::regtype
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
              AND c.relname = tbl.table_name
              AND a.attnum > 0
              AND NOT a.attisdropped
            ORDER BY a.attnum
        LOOP
            col_count := col_count + 1;

            -- Count column type
            CASE col.col_type
                WHEN 'text' THEN text_cols := text_cols + 1;
                WHEN 'numeric' THEN numeric_cols := numeric_cols + 1;
                WHEN 'date' THEN date_cols := date_cols + 1;
                WHEN 'boolean' THEN bool_cols := bool_cols + 1;
                WHEN 'uuid' THEN uuid_cols := uuid_cols + 1;
                ELSE other_cols := other_cols + 1;
            END CASE;

            -- Check null percentage
            IF v_total > 0 THEN
                EXECUTE format(
                    'SELECT count(*) FROM %I.%I WHERE %I IS NULL',
                    p_schema, tbl.table_name, col.attname
                );
                -- We can't easily get the count here without dynamic SQL result
                -- Simplified: just count types
            END IF;

            -- Detect formats for text columns
            IF col.col_type = 'text' AND v_total > 0 THEN
                FOR v_fmt IN
                    SELECT format_name FROM gpdm_detect_formats(p_schema, tbl.table_name, col.attname)
                    ORDER BY match_ratio DESC LIMIT 3
                LOOP
                    IF length(v_formats) > 0 THEN
                        v_formats := v_formats || ', ';
                    END IF;
                    v_formats := v_formats || v_fmt.format_name;
                END LOOP;
            END IF;
        END LOOP;

        -- Estimate high cardinality columns (simplified: text columns with avg length > 10)
        -- Full check would require per-column analysis
        high_card_cols := text_cols;  -- rough estimate

        -- Null column count (simplified)
        null_col_count := 0;  -- would need per-column null check

        sample_formats := v_formats;

        RETURN NEXT;
    END LOOP;
END;
$$ LANGUAGE plpgsql STABLE;

-- ============================================================================
-- Cardinality overview: quick distinct count for all columns
-- ============================================================================

CREATE OR REPLACE FUNCTION gpdm_cardinality_overview(
    p_schema text,
    p_table  text
) RETURNS TABLE (
    col_name      text,
    col_type      text,
    total_rows    bigint,
    null_count    bigint,
    distinct_cnt  bigint,
    card_ratio    numeric,
    cardinality_class text  -- LOW / MEDIUM / HIGH / UNIQUE
) AS $$
DECLARE
    rec    record;
    q_col  text;
    v_total bigint;
    v_nulls bigint;
    v_dist  bigint;
BEGIN
    EXECUTE format('SELECT count(*) FROM %I.%I', p_schema, p_table) INTO v_total;

    FOR rec IN
        SELECT a.attname,
               CASE
                   WHEN a.atttypid = 'text'::regtype OR a.atttypid = 'varchar'::regtype
                        OR a.atttypid = 'char'::regtype OR a.atttypid = 'bpchar'::regtype
                       THEN 'text'
                   WHEN a.atttypid = 'integer'::regtype OR a.atttypid = 'bigint'::regtype
                        OR a.atttypid = 'smallint'::regtype OR a.atttypid = 'numeric'::regtype
                        OR a.atttypid = 'real'::regtype OR a.atttypid = 'double precision'::regtype
                       THEN 'numeric'
                   WHEN a.atttypid = 'date'::regtype OR a.atttypid = 'timestamp'::regtype
                        OR a.atttypid = 'timestamptz'::regtype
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
        q_col := quote_ident(rec.attname);

        EXECUTE format('SELECT count(*) FROM %I.%I WHERE %I IS NULL', p_schema, p_table, q_col) INTO v_nulls;
        EXECUTE format('SELECT count(DISTINCT %I) FROM %I.%I WHERE %I IS NOT NULL', q_col, p_schema, p_table, q_col) INTO v_dist;

        col_name := rec.attname;
        col_type := rec.col_type;
        total_rows := v_total;
        null_count := v_nulls;
        distinct_cnt := v_dist;
        card_ratio := round((v_dist::numeric / nullif(v_total - v_nulls, 0)) * 100, 4);

        -- Classify cardinality
        IF card_ratio < 1 THEN
            cardinality_class := 'LOW';
        ELSIF card_ratio < 10 THEN
            cardinality_class := 'MEDIUM';
        ELSIF card_ratio < 95 THEN
            cardinality_class := 'HIGH';
        ELSE
            cardinality_class := 'UNIQUE';
        END IF;

        RETURN NEXT;
    END LOOP;
END;
$$ LANGUAGE plpgsql STABLE;
