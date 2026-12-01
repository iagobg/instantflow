defmodule Instantflow.Repo.Migrations.CreateOrganizationRoles do
  use Ecto.Migration

  # These identities already appear in grants and immutable workflow publications.
  @presets """
  (VALUES
    ('teacher', 'Professor', ARRAY[]::text[]),
    ('admissions', 'Admissões', '{}'),
    ('head', 'Coordenação', '{finance_view}'),
    ('finance', 'Financeiro', '{finance,finance_view}'),
    ('finance_allocator', 'Alocação financeira', '{finance_allocator,finance_view}'),
    ('finance_reverser', 'Estorno financeiro', '{finance_reverser,finance_view}'),
    ('operations', 'Operações', '{}'),
    ('it', 'TI', '{}'),
    ('dean', 'Direção', '{}'),
    ('counselor', 'Orientação', '{}'),
    ('python_author', 'Python: autoria', '{python_author}'),
    ('python_reviewer', 'Python: revisão e ativação', '{python_reviewer}'),
    ('python_binder', 'Python: vincular ao fluxo', '{python_binder}'),
    ('python_execute', 'Python: executar', '{python_execute}'),
    ('python_source', 'Python: consultar código', '{python_source}')
  ) AS preset(key, name, permissions)
  """

  def up do
    create table(:organization_roles) do
      add :organization_id, references(:organizations), null: false
      add :key, :text, null: false
      add :name, :text, null: false
      add :permissions, {:array, :text}, null: false, default: []
      add :revision, :integer, null: false, default: 1
      timestamps(type: :utc_datetime)
    end

    create unique_index(:organization_roles, [:organization_id, :key])

    create unique_index(:organization_roles, [:organization_id, "lower(name)"],
             name: :organization_roles_unique_name
           )

    create constraint(:organization_roles, :valid_role_identity,
             check: """
             key ~ '^[a-z][a-z0-9_-]{0,63}$' AND key NOT IN ('admin','staff','parent','external')
             AND char_length(name) BETWEEN 1 AND 120 AND name = btrim(name)
             """
           )

    create constraint(:organization_roles, :known_permissions,
             check: """
             permissions <@ ARRAY['finance_view','finance','finance_allocator','finance_reverser',
               'python_author','python_reviewer','python_binder','python_execute','python_source']::text[]
             AND array_position(permissions, NULL) IS NULL
             """
           )

    # Prevent a concurrent provision between the backfill and trigger installation.
    execute "LOCK TABLE organizations IN SHARE ROW EXCLUSIVE MODE"

    execute """
    INSERT INTO organization_roles (organization_id, key, name, permissions, inserted_at, updated_at)
    SELECT org.id, preset.key, preset.name, preset.permissions, now(), now()
    FROM organizations AS org CROSS JOIN #{@presets}
    """

    execute """
    CREATE FUNCTION public.seed_organization_role_presets() RETURNS trigger
    LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    BEGIN
      INSERT INTO public.organization_roles (organization_id, key, name, permissions, inserted_at, updated_at)
      SELECT NEW.id, preset.key, preset.name, preset.permissions, now(), now() FROM #{@presets};
      RETURN NEW;
    END;
    $$
    """

    execute "REVOKE ALL ON FUNCTION public.seed_organization_role_presets() FROM PUBLIC"

    execute """
    CREATE TRIGGER seed_role_presets AFTER INSERT ON organizations FOR EACH ROW
    WHEN (current_setting('instantflow.role_preset', true) IS DISTINCT FROM 'empty')
    EXECUTE FUNCTION public.seed_organization_role_presets()
    """

    execute "ALTER TABLE organization_roles ENABLE ROW LEVEL SECURITY"

    execute """
    CREATE POLICY tenant_isolation ON organization_roles
    USING (organization_id = NULLIF(current_setting('instantflow.organization_id', true), '')::bigint)
    WITH CHECK (organization_id = NULLIF(current_setting('instantflow.organization_id', true), '')::bigint)
    """

    execute """
    GRANT SELECT, INSERT, UPDATE(name, permissions, revision, updated_at)
    ON organization_roles TO instantflow_runtime
    """

    execute "GRANT USAGE, SELECT ON SEQUENCE organization_roles_id_seq TO instantflow_runtime"

    execute """
    ALTER TABLE membership_grants
      DROP CONSTRAINT registered_role,
      ADD CONSTRAINT grant_organization_role FOREIGN KEY (organization_id, role)
      REFERENCES organization_roles (organization_id, key)
    """
  end

  def down,
    do: raise("Restore a coordinated backup to roll back organization-defined roles and grants.")
end
