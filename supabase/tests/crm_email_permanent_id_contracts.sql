-- Contracts for the crm.email_message permanent message id (popcre/shared-db#8784).
-- One message in one mailbox is stored once; everything else is still stored. Fixtures roll back.
begin;

do $contracts$
declare
  v_tag constant text := 'ZZTEST-8784 ' || gen_random_uuid()::text;
  v_count bigint;
  v_constraint text;
begin
  -- Copies stored before this change have neither value. They must all stay.
  insert into crm.email_message (external_source, external_id, subject)
  select 'zztest-8784', v_tag || ' old ' || n, v_tag from generate_series(1, 3) n;

  insert into crm.email_message (external_source, external_id, subject, source_mailbox, internet_message_id)
  values ('zztest-8784', v_tag || ' a', v_tag, 'one@popcre.example', v_tag);

  -- The same message under a new Outlook id is refused, by this index and no other.
  begin
    insert into crm.email_message (external_source, external_id, subject, source_mailbox, internet_message_id)
    values ('zztest-8784', v_tag || ' b', v_tag, 'one@popcre.example', v_tag);
    raise exception 'the same permanent id in the same mailbox was stored twice';
  exception when unique_violation then
    get stacked diagnostics v_constraint = constraint_name;
    if v_constraint <> 'crm_email_message_mailbox_internet_id_uidx' then
      raise exception 'refused by % instead of the permanent id index', v_constraint;
    end if;
  end;

  -- ON CONFLICT can name the pair.
  insert into crm.email_message (external_source, external_id, subject, source_mailbox, internet_message_id)
  values ('zztest-8784', v_tag || ' c', v_tag, 'one@popcre.example', v_tag)
  on conflict (source_mailbox, internet_message_id) do nothing;

  insert into crm.email_message (external_source, external_id, subject, source_mailbox, internet_message_id) values
    -- the same message received by another captured mailbox
    ('zztest-8784', v_tag || ' d', v_tag, 'two@popcre.example', v_tag),
    -- a separate message with identical content
    ('zztest-8784', v_tag || ' e', v_tag, 'one@popcre.example', v_tag || ' other'),
    -- messages without a permanent id
    ('zztest-8784', v_tag || ' f', v_tag, 'one@popcre.example', null),
    ('zztest-8784', v_tag || ' g', v_tag, 'one@popcre.example', null);

  -- 3 old, 1 first, 4 allowed.
  select count(*) into v_count from crm.email_message where subject = v_tag;
  if v_count <> 8 then
    raise exception 'expected 8 stored emails, found %', v_count;
  end if;

  raise notice 'email permanent id contracts passed';
end;
$contracts$;

rollback;
