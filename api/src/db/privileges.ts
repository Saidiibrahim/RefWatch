// Static SQL, evaluated with the host's existing marker/role query. Refuse
// broad built-in roles and credentials that can grant or change admission.
export const safeRuntimeRole = `
  not pg_has_role(current_user, 'pg_write_all_data', 'member')
  and not pg_has_role(current_user, 'pg_read_all_data', 'member')
  and not has_schema_privilege(current_user, 'public', 'create')
  and not has_table_privilege(current_user, 'public.app_users', 'insert,delete,truncate,trigger')
  and not has_any_column_privilege(current_user, 'public.app_users', 'insert')
  and not has_column_privilege(current_user, 'public.app_users', 'id', 'update')
  and not has_column_privilege(current_user, 'public.app_users', 'clerk_user_id', 'update')
  and not has_column_privilege(current_user, 'public.app_users', 'access_revoked_at', 'update')
  and not has_column_privilege(current_user, 'public.app_users', 'workos_user_id', 'update')
  and not has_column_privilege(current_user, 'public.app_users', 'workos_client_id', 'update')
  and not has_column_privilege(current_user, 'public.account_deletion_requests', 'requested_at', 'insert')
  and not has_column_privilege(current_user, 'public.account_deletion_requests', 'completed_at', 'insert')
  and not exists (
    select from (values
      ('public.workos_activation'::regclass, 'insert,update'),
      ('public.runtime_database_markers'::regclass, 'insert,update'),
      ('public.mutation_ledger_epochs'::regclass, 'insert,update'),
      ('public.workos_events'::regclass, 'update'),
      ('public.account_deletion_requests'::regclass, 'update'),
      ('public.match_deletion_intents'::regclass, 'update')
    ) as protected(relation, denied)
    where has_any_column_privilege(current_user, relation, denied)
       or has_table_privilege(current_user, relation, 'delete,truncate,trigger')
  )
`;
