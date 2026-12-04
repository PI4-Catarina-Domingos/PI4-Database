-- Proposta ABD. Pressupõe 003_doctors e ignora campos de estado da proposta 004.
-- Executar num único bloco transacional.
CREATE VIEW pi4.v_doctors_clinics WITH (security_invoker = true) AS
SELECT d.id AS doctor_id, d.name AS doctor_name, dc.id AS association_id,
       dc.clinic_id, c.name AS clinic_name
FROM pi4.doctors d
LEFT JOIN pi4.doctor_clinics dc ON dc.doctor_id = d.id
LEFT JOIN pi4.clinics c ON c.id = dc.clinic_id;

REVOKE ALL ON pi4.v_doctors_clinics FROM PUBLIC;
