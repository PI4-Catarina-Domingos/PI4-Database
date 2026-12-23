import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import crypto from "node:crypto";
import { fileURLToPath } from "node:url";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const MIGRATION_PATH = path.join(ROOT, "migrations", "014_patient_details_odontogram.sql");

test("014_patient_details_odontogram.sql exists with LF line endings and non-empty SHA-256", () => {
  const bytes = fs.readFileSync(MIGRATION_PATH);
  assert.ok(bytes.length > 0, "migration must not be empty");
  assert.equal(bytes.includes(Buffer.from("\r\n")), false, "SQL migrations must use LF line endings");
  const digest = crypto.createHash("sha256").update(bytes).digest("hex");
  assert.match(digest, /^[0-9a-f]{64}$/);
});

test("014 defines patient demographic/clinical columns, unique clinic NIF and touch trigger", () => {
  const sql = fs.readFileSync(MIGRATION_PATH, "utf8");
  for (const col of ["gender", "age", "birth_date", "phone", "email", "nif", "notes", "updated_at"]) {
    assert.match(sql, new RegExp(`ADD COLUMN\\s+${col}\\b`), `missing column ${col}`);
  }
  assert.match(sql, /CREATE UNIQUE INDEX patients_clinic_nif_unique_idx[\s\S]*ON pi4\.patients \(clinic_id, nif\)[\s\S]*WHERE nif IS NOT NULL/);
  assert.match(sql, /CREATE TRIGGER patients_touch[\s\S]*EXECUTE FUNCTION pi4\.touch_updated_at\(\)/);
});

test("014 creates FDI tooth catalog (52 teeth), patient_odontogram, work_teeth, audit rules and least-privilege grants", () => {
  const sql = fs.readFileSync(MIGRATION_PATH, "utf8");
  assert.match(sql, /CREATE TABLE pi4\.tooth_definitions\b/);
  assert.match(sql, /generate_series\(1,\s*4\)/);
  assert.match(sql, /generate_series\(1,\s*8\)/);
  assert.match(sql, /generate_series\(5,\s*8\)/);
  assert.match(sql, /generate_series\(1,\s*5\)/);
  assert.match(sql, /CREATE TABLE pi4\.patient_odontogram\b/);
  assert.match(sql, /CREATE TABLE pi4\.work_teeth\b/);
  assert.match(sql, /REVOKE ALL ON TABLE pi4\.tooth_definitions, pi4\.patient_odontogram, pi4\.work_teeth FROM PUBLIC/);
  assert.match(sql, /'PATIENT_ODONTOGRAM'[\s\S]*'WORK_TOOTH'/);
  assert.match(sql, /pi4_runtime_development[\s\S]*pi4_runtime/);
  assert.match(sql, /ON pi4\.patients TO/);
  assert.match(sql, /ON pi4\.patient_odontogram TO/);
  assert.match(sql, /ON pi4\.work_teeth TO/);
});
