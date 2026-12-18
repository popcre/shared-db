-- derived-from: none
-- #7749: A reply and its parent must belong to the same MG code request.
begin;
set local lock_timeout = '5s';
set local statement_timeout = '2min';

alter table core."mgCodeRequestComment"
  add constraint "mgCodeRequestComment_request_id_id_key" unique (request_id, id),
  drop constraint "mgCodeRequestComment_parent_comment_id_fkey",
  add constraint "mgCodeRequestComment_parent_comment_id_fkey"
    foreign key (request_id, parent_comment_id)
    references core."mgCodeRequestComment" (request_id, id);

commit;
