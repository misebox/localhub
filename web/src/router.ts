import { createRouter } from "@solidjs/router";
import { GlobalActivityPage, ProjectActivityPage } from "./pages/ActivityPage.tsx";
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
import { DeskPage } from "./pages/DeskPage.tsx";
import { GeneralPage } from "./pages/GeneralPage.tsx";
import { TemplatesPage } from "./pages/TemplatesPage.tsx";
import { TreePage } from "./pages/TreePage.tsx";

const PROPOSAL_TABS = [
  { path: "/", component: ConversationPage },
  { path: "/commits", component: ProposalCommitsPage },
  { path: "/files", component: ProposalFilesPage },
  { path: "/conflicts", component: ConflictsPage },
];

export const Router = createRouter({
  routes: [
    { path: "/", component: DashboardPage },
    { path: "/settings", component: GlobalSettingsPage },
    { path: "/activity", component: GlobalActivityPage },
    {
      // The pages of one project; their paths are from here.
      path: "/projects/:project",
      children: [
        { path: "/", component: OverviewPage },
        { path: "/issues", component: IssuesPage },
        { path: "/issues/new", component: NewIssuePage },
        { path: "/proposals", component: ProposalsPage },
        { path: "/proposals/new", component: NewProposalPage },
        { path: "/branches", component: BranchesPage },
        { path: "/commits/*ref", component: BranchCommitsPage },
        { path: "/commit/:hash", component: CommitPage },
        { path: "/tree/*at", component: TreePage },
        { path: "/blob/*at", component: BlobPage },
        { path: "/docs", component: DocsPage },
        { path: "/desk", component: DeskPage },
        { path: "/activity", component: ProjectActivityPage },
        { path: "/settings", component: PolicyPage },
        { path: "/settings/templates", component: TemplatesPage },
        { path: "/settings/memory", component: MemoryPage },
        { path: "/settings/commands", component: CommandsPage },
        { path: "/settings/commands/new", component: NewCommandPage },
        { path: "/settings/commands/:name", component: CommandPage },
        { path: "/settings/commands/:name/edit", component: EditCommandPage },
        { path: "/settings/runs/:id", component: RunPage, matchFilters: { id: /^\d+$/ } },
        { path: "/settings/triggers", component: TriggersPage },
        { path: "/settings/triggers/new", component: NewTriggerPage },
        { path: "/settings/triggers/:name", component: TriggerPage },
        { path: "/settings/triggers/:name/edit", component: EditTriggerPage },
        { path: "/settings/labels", component: LabelsPage },
        { path: "/settings/general", component: GeneralPage },
        {
          path: "/issues/:id",
          component: ItemLayout,
          matchFilters: { id: /^\d+$/ },
          children: [{ path: "/", component: ConversationPage }],
        },
        {
          path: "/proposals/:id",
          component: ItemLayout,
          matchFilters: { id: /^\d+$/ },
          children: PROPOSAL_TABS,
        },
        // By the number alone, as a link in a text can be; it goes on to the page of the kind.
        {
          path: "/:id",
          component: ItemLayout,
          matchFilters: { id: /^\d+$/ },
          children: PROPOSAL_TABS,
        },
        { path: "*rest", component: NotFoundPage },
      ],
    },
    { path: "*rest", component: NotFoundPage },
  ],
});
