-- Prépare la base d'une appli. Lancé par nouvelle-appli.sh, qui fournit :app, :auth_pw et :api_pw.
-- Peut être relancé sans danger.

-- 1. Rôles communs, attendus par supabase-js. NOLOGIN : personne ne se connecte avec.
SELECT format('CREATE ROLE %I NOLOGIN NOINHERIT %s', r, o)
FROM (VALUES ('anon', ''), ('authenticated', ''), ('service_role', 'BYPASSRLS')) v(r, o)
WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = r) \gexec

-- 2. Les deux comptes de CETTE appli : un pour Auth, un pour l'API.
SELECT format('CREATE ROLE %I', r)
FROM (VALUES (:'app' || '_auth'), (:'app' || '_api')) v(r)
WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = r) \gexec
SELECT :'app' || '_auth' AS auth_role, :'app' || '_api' AS api_role \gset
ALTER ROLE :"auth_role" LOGIN NOINHERIT PASSWORD :'auth_pw';
ALTER ROLE :"api_role"  LOGIN NOINHERIT PASSWORD :'api_pw';
GRANT anon, authenticated, service_role TO :"api_role";

-- 3. Cloisonnement : seuls ces deux comptes peuvent entrer dans cette base.
REVOKE ALL ON DATABASE :"app" FROM PUBLIC;
REVOKE CONNECT ON DATABASE postgres, template1 FROM PUBLIC;
GRANT CONNECT, CREATE ON DATABASE :"app" TO :"auth_role";
GRANT CONNECT ON DATABASE :"app" TO :"api_role";

-- 4. Le schéma "auth" appartient au service Auth, qui y crée ses tables au démarrage.
CREATE SCHEMA IF NOT EXISTS auth AUTHORIZATION :"auth_role";
GRANT USAGE ON SCHEMA auth TO anon, authenticated, service_role;
ALTER ROLE :"auth_role" IN DATABASE :"app" SET search_path = auth;

-- 5. Le schéma "public" contient tes tables, exposées par l'API.
GRANT USAGE ON SCHEMA public TO anon, authenticated, service_role;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON TABLES    TO anon, authenticated, service_role;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON SEQUENCES TO anon, authenticated, service_role;

-- 6. Schéma privé pour les fonctions internes : l'API n'expose que "public".
CREATE SCHEMA IF NOT EXISTS plateforme;

-- 7. Sécurité par défaut : toute nouvelle table de "public" est verrouillée (RLS activée).
CREATE OR REPLACE FUNCTION plateforme.activer_rls() RETURNS event_trigger
LANGUAGE plpgsql SET search_path = pg_catalog AS $$
DECLARE t record;
BEGIN
  FOR t IN SELECT * FROM pg_event_trigger_ddl_commands()
           WHERE object_type IN ('table', 'partitioned table') AND schema_name = 'public'
  LOOP
    EXECUTE format('ALTER TABLE %s ENABLE ROW LEVEL SECURITY', t.object_identity);
  END LOOP;
END $$;
DROP EVENT TRIGGER IF EXISTS activer_rls;
CREATE EVENT TRIGGER activer_rls ON ddl_command_end
  WHEN TAG IN ('CREATE TABLE', 'CREATE TABLE AS', 'SELECT INTO')
  EXECUTE FUNCTION plateforme.activer_rls();

-- 8. Prévient l'API quand la structure change, pour qu'elle voie les nouvelles tables aussitôt.
CREATE OR REPLACE FUNCTION plateforme.recharger_api() RETURNS event_trigger
LANGUAGE plpgsql AS $$ BEGIN NOTIFY pgrst, 'reload schema'; END $$;
DROP EVENT TRIGGER IF EXISTS recharger_api;
CREATE EVENT TRIGGER recharger_api ON ddl_command_end EXECUTE FUNCTION plateforme.recharger_api();
