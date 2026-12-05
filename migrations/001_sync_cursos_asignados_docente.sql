-- ==============================================================================
-- MIGRACIÓN 001: SINCRONIZACIÓN AUTOMÁTICA DOCENTE <-> CURSOS (CAPA 3)
-- Proyecto Supabase: hgasvotbwatoznnizmzr
-- Idempotente: puede ejecutarse múltiples veces sin afectar datos existentes.
-- ==============================================================================

BEGIN;

-- 1. Índice parcial para listar rápidamente cursos activos disponibles (sin docente)
CREATE INDEX IF NOT EXISTS idx_courses_disponibles
    ON public.courses (area, ciclovirtual)
    WHERE ("docenteId" IS NULL OR BTRIM("docenteId") = '') AND COALESCE(estado, 'Activo') = 'Activo';

-- 2. Función atómica que recalcula users."cursosAsignados" tomando courses."docenteId"
--    como única fuente de verdad (ordena IDs para evitar deadlocks concurrentes).
CREATE OR REPLACE FUNCTION public.recalcular_cursos_asignados_docente(p_docente_ids TEXT[])
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_ids TEXT[];
BEGIN
    IF p_docente_ids IS NULL THEN
        RETURN;
    END IF;

    SELECT ARRAY_AGG(DISTINCT d_id ORDER BY d_id)
    INTO v_ids
    FROM unnest(p_docente_ids) AS d_id
    WHERE d_id IS NOT NULL AND BTRIM(d_id) <> '';

    IF v_ids IS NULL OR cardinality(v_ids) = 0 THEN
        RETURN;
    END IF;

    UPDATE public.users u
    SET "cursosAsignados" = COALESCE(
        (
            SELECT jsonb_agg(c.id ORDER BY c.id)
            FROM public.courses c
            WHERE c."docenteId" = u.id
              AND COALESCE(LOWER(c.estado), 'activo') <> 'inactivo'
        ),
        '[]'::jsonb
    )
    WHERE u.id = ANY(v_ids);
END;
$$;

-- 3. Trigger function disparada ante cambios en courses."docenteId" o courses.estado
CREATE OR REPLACE FUNCTION public.trg_sync_cursos_asignados_docente()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        IF NEW."docenteId" IS NOT NULL AND BTRIM(NEW."docenteId") <> '' THEN
            PERFORM public.recalcular_cursos_asignados_docente(ARRAY[NEW."docenteId"]);
        END IF;
        RETURN NEW;
    ELSIF TG_OP = 'DELETE' THEN
        IF OLD."docenteId" IS NOT NULL AND BTRIM(OLD."docenteId") <> '' THEN
            PERFORM public.recalcular_cursos_asignados_docente(ARRAY[OLD."docenteId"]);
        END IF;
        RETURN OLD;
    ELSIF TG_OP = 'UPDATE' THEN
        IF OLD."docenteId" IS DISTINCT FROM NEW."docenteId"
           OR OLD.estado IS DISTINCT FROM NEW.estado THEN
            PERFORM public.recalcular_cursos_asignados_docente(ARRAY[OLD."docenteId", NEW."docenteId"]);
        END IF;
        RETURN NEW;
    END IF;
    RETURN NULL;
END;
$$;

-- Principio de mínimo privilegio: impedir invocación directa por roles públicos de PostgREST
REVOKE ALL ON FUNCTION public.recalcular_cursos_asignados_docente(TEXT[]) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.trg_sync_cursos_asignados_docente() FROM PUBLIC;

DROP TRIGGER IF EXISTS trg_courses_sync_docente_cursos ON public.courses;
CREATE TRIGGER trg_courses_sync_docente_cursos
AFTER INSERT OR UPDATE OF "docenteId", estado OR DELETE ON public.courses
FOR EACH ROW
EXECUTE FUNCTION public.trg_sync_cursos_asignados_docente();

-- 4. Saneamiento único (backfill) de datos existentes en Supabase:
--    a) Normalizar cadenas vacías en courses."docenteId" a NULL
UPDATE public.courses
SET "docenteId" = NULL,
    docente = NULL
WHERE "docenteId" IS NOT NULL AND BTRIM("docenteId") = '';

--    b) Reconciliar users."cursosAsignados" de TODOS los docentes con courses."docenteId"
UPDATE public.users u
SET "cursosAsignados" = COALESCE(
    (
        SELECT jsonb_agg(c.id ORDER BY c.id)
        FROM public.courses c
        WHERE c."docenteId" = u.id
          AND COALESCE(LOWER(c.estado), 'activo') <> 'inactivo'
    ),
    '[]'::jsonb
)
WHERE LOWER(u.rol) IN ('docente', 'profesor', 'profesora');

COMMIT;
