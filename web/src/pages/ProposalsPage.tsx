import { PROPOSAL_COLUMNS } from "../lists/columns.tsx";
import { ItemListPage } from "../lists/ItemListPage.tsx";

export function ProposalsPage() {
  return <ItemListPage kind="proposal" title="Proposals" columns={PROPOSAL_COLUMNS} />;
}
