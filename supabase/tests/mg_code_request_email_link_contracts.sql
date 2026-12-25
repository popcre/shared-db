-- #8272: the email link saves whichever log the service writes to.
begin;

do $test$
declare
  request_id_ integer;
  missing_id integer;
begin
  select coalesce(max(id), 0) + 1000 into missing_id from app.email_logs;

  -- An id app.email_logs does not hold, as on live.
  insert into core."mgCodeRequest" (created_by, email_log_id)
    values (1, missing_id) returning id into request_id_;
  insert into core."mgCodeRequestComment" (request_id, body, action, created_by, email_log_id)
    values (request_id_, 'Submitted for review.', 'submit', 1, missing_id);

  -- The other links stay enforced.
  begin
    insert into core."mgCodeRequestComment" (request_id, body, action, created_by)
      values (-1, 'No such request', 'submit', 1);
    raise exception 'accepted a comment on a request that does not exist';
  exception when foreign_key_violation then
    null;
  end;
end
$test$;

rollback;
