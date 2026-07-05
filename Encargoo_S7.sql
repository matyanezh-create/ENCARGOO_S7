/* ============================================================================
   PRY2206 - Experiencia 3 - Semana 7
   Actividad: Componentes avanzados de PL/SQL
   Caso: Clinica MAXSALUD - pagos morosos

   ============================================================================ */

SET SERVEROUTPUT ON;

/* Limpieza de objetos para permitir re-ejecuciones durante pruebas. */
BEGIN
    EXECUTE IMMEDIATE 'DROP TRIGGER trg_bi_comprobante_mora';
EXCEPTION
    WHEN OTHERS THEN
        IF SQLCODE != -4080 THEN
            RAISE;
        END IF;
END;
/

BEGIN
    EXECUTE IMMEDIATE 'DROP PROCEDURE sp_genera_pago_moroso';
EXCEPTION
    WHEN OTHERS THEN
        IF SQLCODE != -4043 THEN
            RAISE;
        END IF;
END;
/

BEGIN
    EXECUTE IMMEDIATE 'DROP FUNCTION fn_nombre_especialidad';
EXCEPTION
    WHEN OTHERS THEN
        IF SQLCODE != -4043 THEN
            RAISE;
        END IF;
END;
/

BEGIN
    EXECUTE IMMEDIATE 'DROP PACKAGE pkg_pago_moroso';
EXCEPTION
    WHEN OTHERS THEN
        IF SQLCODE != -4043 THEN
            RAISE;
        END IF;
END;
/

/* Reinicio de la secuencia para que los comprobantes comiencen en 1
   cada vez que se pruebe la solucion completa. */
BEGIN
    EXECUTE IMMEDIATE 'DROP SEQUENCE seq_comprobante_mora';
EXCEPTION
    WHEN OTHERS THEN
        IF SQLCODE != -2289 THEN
            RAISE;
        END IF;
END;
/

CREATE SEQUENCE seq_comprobante_mora START WITH 1 INCREMENT BY 1 NOCACHE;

/* ============================================================================
   PACKAGE
   Contiene las dos variables publicas solicitadas y la funcion publica para
   calcular el descuento de tercera edad sobre la multa.
   ============================================================================ */
CREATE OR REPLACE PACKAGE pkg_pago_moroso AS
    /* Variable publica que almacena la multa calculada antes del descuento. */
    gv_valor_multa NUMBER := 0;

    /* Variable publica que almacena el monto descontado por tercera edad. */
    gv_valor_descto NUMBER := 0;

    /* Funcion publica:
       - Recibe fecha de nacimiento, fecha de atencion y multa base.
       - Si el paciente tiene mas de 70 anos a la fecha de atencion, obtiene
         el porcentaje desde PORC_DESCTO_3RA_EDAD y retorna el monto de descuento.
       - Si no corresponde descuento, retorna 0.
    */
    FUNCTION fn_descuento_3ra_edad(
        p_fecha_nacimiento IN DATE,
        p_fecha_atencion   IN DATE,
        p_monto_multa      IN NUMBER
    ) RETURN NUMBER;
END pkg_pago_moroso;
/

CREATE OR REPLACE PACKAGE BODY pkg_pago_moroso AS
    FUNCTION fn_descuento_3ra_edad(
        p_fecha_nacimiento IN DATE,
        p_fecha_atencion   IN DATE,
        p_monto_multa      IN NUMBER
    ) RETURN NUMBER
    IS
        v_edad          NUMBER := 0;
        v_porc_descto   NUMBER := 0;
        v_monto_descto  NUMBER := 0;
    BEGIN
        /* Calculo de edad exacta en anos cumplidos a la fecha de atencion. */
        v_edad := TRUNC(MONTHS_BETWEEN(p_fecha_atencion, p_fecha_nacimiento) / 12);

        IF v_edad > 70 THEN
            /* Se obtiene el porcentaje correspondiente al tramo de edad
               desde la tabla definida en el script de la asignatura. */
            SELECT NVL(MAX(porcentaje_descto), 0)
              INTO v_porc_descto
              FROM porc_descto_3ra_edad
             WHERE v_edad BETWEEN anno_ini AND anno_ter;

            /* Monto descontado = multa base * porcentaje / 100. */
            v_monto_descto := ROUND(p_monto_multa * v_porc_descto / 100);
        ELSE
            v_monto_descto := 0;
        END IF;

        gv_valor_descto := v_monto_descto;
        RETURN v_monto_descto;
    EXCEPTION
        WHEN NO_DATA_FOUND THEN
            gv_valor_descto := 0;
            RETURN 0;
    END fn_descuento_3ra_edad;
END pkg_pago_moroso;
/

SHOW ERRORS PACKAGE pkg_pago_moroso;
SHOW ERRORS PACKAGE BODY pkg_pago_moroso;

/* ============================================================================
   FUNCION ALMACENADA
   Retorna el nombre de la especialidad asociada a la atencion medica.
   ============================================================================ */
CREATE OR REPLACE FUNCTION fn_nombre_especialidad(
    p_esp_id IN especialidad.esp_id%TYPE
) RETURN VARCHAR2
IS
    v_nombre_especialidad especialidad.nombre%TYPE;
BEGIN
    SELECT nombre
      INTO v_nombre_especialidad
      FROM especialidad
     WHERE esp_id = p_esp_id;

    RETURN v_nombre_especialidad;
EXCEPTION
    WHEN NO_DATA_FOUND THEN
        RETURN 'Sin especialidad';
END fn_nombre_especialidad;
/

SHOW ERRORS FUNCTION fn_nombre_especialidad;

/* ============================================================================
   TRIGGER
   Antes de insertar en COMPROBANTE_MORA:
   - Asigna ID_COMPROBANTE usando la secuencia SEQ_COMPROBANTE_MORA.
   - Si FECHA_EMISION viene nula, registra SYSDATE.
   ============================================================================ */
CREATE OR REPLACE TRIGGER trg_bi_comprobante_mora
BEFORE INSERT ON comprobante_mora
FOR EACH ROW
BEGIN
    IF :NEW.id_comprobante IS NULL THEN
        :NEW.id_comprobante := seq_comprobante_mora.NEXTVAL;
    END IF;

    IF :NEW.fecha_emision IS NULL THEN
        :NEW.fecha_emision := SYSDATE;
    END IF;
END;
/

SHOW ERRORS TRIGGER trg_bi_comprobante_mora;

/* ============================================================================
   PROCEDIMIENTO PRINCIPAL
   Genera la informacion de atenciones pagadas fuera de plazo durante el ano
   anterior a la ejecucion del proceso.
   ============================================================================ */
CREATE OR REPLACE PROCEDURE sp_genera_pago_moroso
IS
    /* VARRAY exigido por el enunciado para almacenar las multas por dia. */
    TYPE t_varray_multas IS VARRAY(8) OF NUMBER;
    v_multas t_varray_multas := t_varray_multas(
        1450, -- 1: Traumatologia
        1650, -- 2: Gastroenterologia y Neurologia
        2100, -- 3: Geriatria
        2500, -- 4: Oftalmologia
        1500, -- 5: Pediatria
        2800, -- 6: Medicina General y Ginecologia
        3200, -- 7: Dermatologia
        2600  -- 8: Valor general para otras especialidades
    );

    v_anno_proceso   NUMBER := EXTRACT(YEAR FROM ADD_MONTHS(SYSDATE, -12));
    v_multa_dia      NUMBER := 0;
    v_multa_base     NUMBER := 0;
    v_descuento      NUMBER := 0;
    v_multa_final    NUMBER := 0;
    v_descuento_pct  NUMBER := 0;
    v_observacion    VARCHAR2(100);

    CURSOR c_morosos IS
        SELECT p.pac_run,
               p.dv_run AS pac_dv_run,
               TRIM(p.pnombre || ' ' || p.snombre || ' ' || p.apaterno || ' ' || p.amaterno) AS pac_nombre,
               a.ate_id,
               a.fecha_atencion,
               pa.fecha_venc_pago,
               pa.fecha_pago,
               TRUNC(pa.fecha_pago) - TRUNC(pa.fecha_venc_pago) AS dias_morosidad,
               e.esp_id,
               fn_nombre_especialidad(e.esp_id) AS especialidad_atencion,
               a.costo AS costo_atencion,
               p.fecha_nacimiento
          FROM paciente p
          JOIN atencion a
            ON a.pac_run = p.pac_run
          JOIN pago_atencion pa
            ON pa.ate_id = a.ate_id
          JOIN medico m
            ON m.med_run = a.med_run
          JOIN especialidad e
            ON e.esp_id = m.esp_id
         WHERE pa.fecha_pago IS NOT NULL
           AND pa.fecha_pago > pa.fecha_venc_pago
           AND EXTRACT(YEAR FROM pa.fecha_venc_pago) = v_anno_proceso
         ORDER BY pa.fecha_venc_pago, p.apaterno, p.amaterno, p.pnombre;
BEGIN
    /* Las tablas de resultado se limpian en tiempo de ejecucion. */
    EXECUTE IMMEDIATE 'TRUNCATE TABLE pago_moroso';
    EXECUTE IMMEDIATE 'TRUNCATE TABLE pago_moroso_totales';
    EXECUTE IMMEDIATE 'TRUNCATE TABLE comprobante_mora';

    FOR r IN c_morosos LOOP
        /* Todas las reglas de negocio de multa se implementan con IF/ELSIF. */
        IF r.especialidad_atencion = 'Traumatologia' THEN
            v_multa_dia := v_multas(1);
        ELSIF r.especialidad_atencion IN ('Gastroenterologia', 'Neurologia') THEN
            v_multa_dia := v_multas(2);
        ELSIF r.especialidad_atencion = 'Geriatria' THEN
            v_multa_dia := v_multas(3);
        ELSIF r.especialidad_atencion = 'Oftalmologia' THEN
            v_multa_dia := v_multas(4);
        ELSIF r.especialidad_atencion = 'Pediatria' THEN
            v_multa_dia := v_multas(5);
        ELSIF r.especialidad_atencion IN ('Medicina General', 'Ginecologia') THEN
            v_multa_dia := v_multas(6);
        ELSIF r.especialidad_atencion = 'Dermatologia' THEN
            v_multa_dia := v_multas(7);
        ELSE
            v_multa_dia := v_multas(8);
        END IF;

        /* Multa base = dias de mora * valor diario de multa. */
        v_multa_base := r.dias_morosidad * v_multa_dia;
        pkg_pago_moroso.gv_valor_multa := v_multa_base;

        /* Uso del constructor publico del package para el descuento. */
        v_descuento := pkg_pago_moroso.fn_descuento_3ra_edad(
                           r.fecha_nacimiento,
                           r.fecha_atencion,
                           v_multa_base
                       );

        IF v_multa_base > 0 THEN
            v_descuento_pct := ROUND((v_descuento / v_multa_base) * 100);
        ELSE
            v_descuento_pct := 0;
        END IF;

        v_multa_final := v_multa_base - v_descuento;

        IF v_descuento_pct > 0 THEN
            v_observacion := 'Descuento tercera edad ' || v_descuento_pct || '%';
        ELSE
            v_observacion := NULL;
        END IF;

        /* Registro del detalle solicitado por el Ministerio de Salud. */
        INSERT INTO pago_moroso (
            pac_run,
            pac_dv_run,
            pac_nombre,
            ate_id,
            fecha_venc_pago,
            fecha_pago,
            dias_morosidad,
            especialidad_atencion,
            costo_atencion,
            monto_multa,
            observacion
        ) VALUES (
            r.pac_run,
            r.pac_dv_run,
            r.pac_nombre,
            r.ate_id,
            r.fecha_venc_pago,
            r.fecha_pago,
            r.dias_morosidad,
            r.especialidad_atencion,
            r.costo_atencion,
            v_multa_final,
            v_observacion
        );

        /* Registro del comprobante de mora. El trigger asigna ID y fecha. */
        INSERT INTO comprobante_mora (
            id_comprobante,
            ate_id,
            pac_run,
            fecha_emision,
            dias_mora,
            multa_dia,
            monto_multa,
            descuento_pct,
            observacion
        ) VALUES (
            NULL,
            r.ate_id,
            r.pac_run,
            NULL,
            r.dias_morosidad,
            v_multa_dia,
            v_multa_final,
            v_descuento_pct,
            v_observacion
        );
    END LOOP;

    /* Resumen por especialidad. Se usa LEFT JOIN para mostrar especialidades
       sin casos, como Medicina General en el ejemplo de resultados. */
    INSERT INTO pago_moroso_totales (
        especialidad_atencion,
        total_multa,
        casos
    )
    SELECT e.nombre AS especialidad_atencion,
           NVL(SUM(pm.monto_multa), 0) AS total_multa,
           COUNT(pm.ate_id) AS casos
      FROM especialidad e
      LEFT JOIN pago_moroso pm
        ON pm.especialidad_atencion = e.nombre
     GROUP BY e.nombre
     ORDER BY e.nombre;

    COMMIT;

    DBMS_OUTPUT.PUT_LINE('Proceso finalizado correctamente.');
    DBMS_OUTPUT.PUT_LINE('Ano procesado: ' || v_anno_proceso);
EXCEPTION
    WHEN OTHERS THEN
        ROLLBACK;
        DBMS_OUTPUT.PUT_LINE('Error en sp_genera_pago_moroso: ' || SQLERRM);
        RAISE;
END sp_genera_pago_moroso;
/

SHOW ERRORS PROCEDURE sp_genera_pago_moroso;

/* ============================================================================
   EJECUCION DEL PROCESO Y CONSULTAS DE VALIDACION
   ============================================================================ */
BEGIN
    sp_genera_pago_moroso;
END;
/

SELECT pac_run,
       pac_dv_run,
       pac_nombre,
       ate_id,
       fecha_venc_pago,
       fecha_pago,
       dias_morosidad,
       especialidad_atencion,
       costo_atencion,
       monto_multa,
       observacion
  FROM pago_moroso
 ORDER BY fecha_venc_pago, pac_nombre;

SELECT especialidad_atencion,
       total_multa,
       casos
  FROM pago_moroso_totales
 ORDER BY especialidad_atencion;

SELECT id_comprobante,
       ate_id,
       pac_run,
       fecha_emision,
       dias_mora,
       multa_dia,
       monto_multa,
       descuento_pct,
       observacion
  FROM comprobante_mora
 ORDER BY id_comprobante;
