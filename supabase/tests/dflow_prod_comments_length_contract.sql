-- #8725 (popcre/designflow-backend#1238): an item comment holds up to 500 characters.
begin;

do $test$
begin
  if not exists (
    select 1 from information_schema.columns
    where table_schema = 'dflow_prod' and table_name = 'comments' and column_name = 'comment'
      and data_type = 'character varying' and character_maximum_length = 500 and is_nullable = 'NO'
  ) then
    raise exception 'dflow_prod.comments.comment must be varchar(500) not null';
  end if;
end
$test$;

rollback;
