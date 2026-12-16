-- #7749: Only comments on the same request can be parents.
begin;

do $test$
declare
  first_request integer;
  second_request integer;
  parent_id integer;
begin
  insert into core."mgCodeRequest" (created_by) values (1) returning id into first_request;
  insert into core."mgCodeRequest" (created_by) values (1) returning id into second_request;

  insert into core."mgCodeRequestComment" (request_id, body, action, created_by)
    values (first_request, 'Parent', 'comment', 1) returning id into parent_id;

  insert into core."mgCodeRequestComment" (request_id, parent_comment_id, body, action, created_by)
    values (first_request, parent_id, 'Same request', 'respond', 1);

  begin
    insert into core."mgCodeRequestComment" (request_id, parent_comment_id, body, action, created_by)
      values (second_request, parent_id, 'Different request', 'respond', 1);
    raise exception 'Accepted a reply to a comment on another request';
  exception when foreign_key_violation then
    null;
  end;
end
$test$;

rollback;
