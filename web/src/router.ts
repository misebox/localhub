import { createRouter } from "@solidjs/router";
import { BlobPage } from "./pages/BlobPage.tsx";
import { BranchCommitsPage } from "./pages/BranchCommitsPage.tsx";
import { CommitPage } from "./pages/CommitPage.tsx";
import { IssuesPage } from "./pages/IssuesPage.tsx";
import {
  ConflictsPage,
  ConversationPage,
  ItemLayout,
  ProposalCommitsPage,
  ProposalFilesPage,
} from "./pages/ItemPage.tsx";
import { NotFoundPage } from "./pages/NotFoundPage.tsx";
import { OverviewPage } from "./pages/OverviewPage.tsx";
import { ProposalsPage } from "./pages/ProposalsPage.tsx";
import { TreePage } from "./pages/TreePage.tsx";

export const Router = createRouter({
  routes: [
    { path: "/", component: OverviewPage },
    { path: "/issues", component: IssuesPage },
    { path: "/proposals", component: ProposalsPage },
    { path: "/commits/*ref", component: BranchCommitsPage },
    { path: "/commit/:hash", component: CommitPage },
    { path: "/tree/*at", component: TreePage },
    { path: "/blob/*at", component: BlobPage },
    {
      path: "/:id",
      component: ItemLayout,
      matchFilters: { id: /^\d+$/ },
      children: [
        { path: "/", component: ConversationPage },
        { path: "/commits", component: ProposalCommitsPage },
        { path: "/files", component: ProposalFilesPage },
        { path: "/conflicts", component: ConflictsPage },
      ],
    },
    { path: "*rest", component: NotFoundPage },
  ],
});
