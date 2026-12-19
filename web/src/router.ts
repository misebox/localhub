import { createRouter } from "@solidjs/router";
import { BlobPage } from "./pages/BlobPage.tsx";
import { BranchCommitsPage } from "./pages/BranchCommitsPage.tsx";
import { BranchesPage } from "./pages/BranchesPage.tsx";
import {
  CommandPage,
  CommandsPage,
  EditCommandPage,
  NewCommandPage,
} from "./pages/CommandsPage.tsx";
import { DashboardPage } from "./pages/DashboardPage.tsx";
import { GlobalSettingsPage } from "./pages/GlobalSettingsPage.tsx";
import { RunPage } from "./pages/RunPage.tsx";
import {
  EditTriggerPage,
  NewTriggerPage,
  TriggerPage,
  TriggersPage,
} from "./pages/TriggersPage.tsx";
import { CommitPage } from "./pages/CommitPage.tsx";
import { IssuesPage } from "./pages/IssuesPage.tsx";
import {
  ConflictsPage,
  ConversationPage,
  ItemLayout,
  ProposalCommitsPage,
  ProposalFilesPage,
} from "./pages/ItemPage.tsx";
import { LabelsPage } from "./pages/LabelsPage.tsx";
import { DocsPage } from "./pages/DocsPage.tsx";
import { MemoryPage } from "./pages/MemoryPage.tsx";
import { NewIssuePage } from "./pages/NewIssuePage.tsx";
import { NewProposalPage } from "./pages/NewProposalPage.tsx";
import { NotFoundPage } from "./pages/NotFoundPage.tsx";
import { OverviewPage } from "./pages/OverviewPage.tsx";
import { PolicyPage } from "./pages/PolicyPage.tsx";
import { ProposalsPage } from "./pages/ProposalsPage.tsx";
import { SettingsPage } from "./pages/SettingsPage.tsx";
import { TreePage } from "./pages/TreePage.tsx";

export const Router = createRouter({
  routes: [
    { path: "/", component: DashboardPage },
    { path: "/settings", component: GlobalSettingsPage },
    {
      // The pages of one project; their paths are from here.
      path: "/projects/:project",
      children: [
        { path: "/", component: OverviewPage },
        { path: "/issues", component: IssuesPage },
        { path: "/issues/new", component: NewIssuePage },
        { path: "/proposals", component: ProposalsPage },
        { path: "/proposals/new", component: NewProposalPage },
        { path: "/project", component: PolicyPage },
        { path: "/project/memory", component: MemoryPage },
        { path: "/project/settings", component: SettingsPage },
        { path: "/project/commands", component: CommandsPage },
        { path: "/project/commands/new", component: NewCommandPage },
        { path: "/project/commands/:name", component: CommandPage },
        { path: "/project/commands/:name/edit", component: EditCommandPage },
        { path: "/project/runs/:id", component: RunPage, matchFilters: { id: /^\d+$/ } },
        { path: "/project/triggers", component: TriggersPage },
        { path: "/project/triggers/new", component: NewTriggerPage },
        { path: "/project/triggers/:name", component: TriggerPage },
        { path: "/project/triggers/:name/edit", component: EditTriggerPage },
        { path: "/project/labels", component: LabelsPage },
        { path: "/project/docs", component: DocsPage },
        { path: "/branches", component: BranchesPage },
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
    },
    { path: "*rest", component: NotFoundPage },
  ],
});
