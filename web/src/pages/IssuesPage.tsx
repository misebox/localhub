import { ISSUE_COLUMNS } from "../lists/columns.tsx";
import { toIssueTree } from "../lists/issueTree.ts";
import { ItemListPage } from "../lists/ItemListPage.tsx";

export function IssuesPage() {
  return <ItemListPage kind="issue" title="Issues" columns={ISSUE_COLUMNS} toTree={toIssueTree} />;
}
