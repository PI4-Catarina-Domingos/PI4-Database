-- Approved 001-016 file bytes. Both the migrator and psql use this temporary manifest.
CREATE TEMP TABLE pi4_expected_migrations ON COMMIT DROP AS
SELECT * FROM (VALUES
  ('001_order_capture.sql', '233eb6a835e74db2fa83205e6200b7a6c9b702e1007d2b343e6c430328a5e275'),
  ('002_auth_sessions.sql', '535ab11784b938e2266f79bde19baa1019ec2e1ffd8ecbccc3d59287985712fc'),
  ('003_doctors.sql', '8d97e9f983383829d932190f1857d6e7aeae66f1b2c74a19eea75094d6a86b51'),
  ('004_doctors_status.sql', '8d38e1605c6ccc827de320e1b7eeb4f9b9b1cf8ad7515f0e285548d2b48c832f'),
  ('005_admin_audit.sql', '32c511c3beb9e7e185733e541642bd8e919c808c4533ccbbd5e963b4fa4528a7'),
  ('006_clinics_profile.sql', '47139a2274b6838c5ea63fbac2c956cdf83981b0c1956fdacc4fd40c2e6e8766'),
  ('007_order_optional_works.sql', '06681ca5e8694935a23c892a0f5b51181d35efe840b1053fb66de69e80af8733'),
  ('008_order_status.sql', '793aaa9e42e094a6a0b175f3758f1a0b82c4ab3a00cfc72fdc4cbe01fc6c0cc7'),
  ('009_core_operations.sql', 'c654d0b4c0ac34a3fc0dcff4057b83a1a95e39200dc8506997f3d8d2e92fba7c'),
  ('010_abd_api.sql', 'e55580571bfd99edcbfa82824f06b4b586b7289cc07bb2d83608f798d34c0978'),
  ('011_patients.sql', 'c105a65ebdede459d010046aae47828b5950a7b8c04408f69272aff1f03f12a4'),
  ('012_operational_workflow.sql', '40395df989aa3854301fc6af63e7910db32553685fe2592950367f8212e655f2'),
  ('013_operational_collaboration.sql', '3753822b5e6ecc60d6666ef19a99064e1e045e037ec7e295feb1cd48125d5ca1'),
  ('014_patient_details_odontogram.sql', '3bb518cf556f9474b84fa2985cbd2067099fce468dd61a142f4b2b795419df68'),
  ('015_site_revisions.sql', 'd87594c50b016bc81503547db2b200202e644ac416cdedd787809baf0e6991ac'),
  ('016_access_events.sql', '6b53480c7fe03d4dc7f4a373f2a62dc5c03ca40526c2a57bdb333e86a42b5a2f')
) AS expected(name, sha256);
