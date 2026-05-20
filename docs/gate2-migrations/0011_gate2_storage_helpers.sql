-- 0011_gate2_storage_helpers.sql  (REVIEW-ONLY, NOT APPLIED)
--
-- Private storage helpers used by storage.objects RLS policies.
-- All SECURITY DEFINER, SET search_path = '', no client EXECUTE grant.
-- See .lovable/plan.md §5, §9.

-- Hardened path parser.
-- Returns the workspace UUID encoded in the object key, or NULL if the key is
-- malformed in ANY of the following ways:
--   * NULL or empty
--   * length > 1024
--   * does not start with 'workspace/'
--   * contains '..', '//', or '\'
--   * second segment is not a lowercase canonical UUID
--   * fewer than 3 segments overall (must have content after workspace/{uuid}/)
create or replace function private._internal_storage_workspace_id(name text)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  parts text[];
  ws_text text;
  ws_uuid uuid;
begin
  if name is null then return null; end if;
  if char_length(name) = 0 or char_length(name) > 1024 then return null; end if;
  if right(name, 1) = '/' then return null; end if;
  if position('..' in name) > 0 then return null; end if;
  if position('//' in name) > 0 then return null; end if;
  if position(E'\\' in name) > 0 then return null; end if;
  if left(name, 10) <> 'workspace/' then return null; end if;

  parts := string_to_array(name, '/');
  -- ['workspace', '{uuid}', '<rest...>']
  if array_length(parts, 1) is null or array_length(parts, 1) < 3 then
    return null;
  end if;

  ws_text := parts[2];
  -- enforce lowercase canonical UUID shape
  if ws_text !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    return null;
  end if;

  -- require non-empty 3rd segment
  if parts[3] is null or char_length(parts[3]) = 0 then
    return null;
  end if;

  begin
    ws_uuid := ws_text::uuid;
  exception when invalid_text_representation then
    return null;
  end;

  return ws_uuid;
end;
$$;

revoke all on function private._internal_storage_workspace_id(text) from public;
revoke all on function private._internal_storage_workspace_id(text) from anon, authenticated;

-- Returns true if the current auth.uid() is a member (any role) of the
-- workspace encoded in the object key. NULL key / unparseable key => false.
create or replace function private._internal_can_access_workspace_object(name text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when private._internal_storage_workspace_id(name) is null then false
    else private._internal_is_workspace_member(
           private._internal_storage_workspace_id(name),
           auth.uid()
         )
  end;
$$;

revoke all on function private._internal_can_access_workspace_object(text) from public;
revoke all on function private._internal_can_access_workspace_object(text) from anon, authenticated;
