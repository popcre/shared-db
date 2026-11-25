Uma,

Your seven steps match everything we agreed for group A. Go ahead.

One change: please claim the six tables on the new group A issue, not on #4251:
https://github.com/popcre/shared-db/issues/6851

#4251 is the older all-at-once switchover (schema map on, `MULTI_SCHEMA` true). This move is table-by-table with a view left behind, so it gets its own issue. Claim `GridAccessLevel`, `GridChildrenLayout`, `GridChildrenLayoutOrder`, `GridLayout`, `GridViewState`, and `grid_cell_notes` in both `dflow_prod` and `plm` there, and link both the forward and the put-back pull requests to it.

Agreed on keeping the pull request to the six grid tables, and on asking before group B.

Thanks,
Albert
