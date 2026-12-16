import { createRouter } from "@solidjs/router";
import { IssuesPage } from "./pages/IssuesPage.tsx";
import { ItemPage } from "./pages/ItemPage.tsx";
import { NotFoundPage } from "./pages/NotFoundPage.tsx";
import { OverviewPage } from "./pages/OverviewPage.tsx";
import { ProposalsPage } from "./pages/ProposalsPage.tsx";

export const Router = createRouter({
  routes: [
    { path: "/", component: OverviewPage },
    { path: "/issues", component: IssuesPage },
    { path: "/proposals", component: ProposalsPage },
    { path: "/:id", component: ItemPage, matchFilters: { id: /^\d+$/ } },
    { path: "*rest", component: NotFoundPage },
  ],
});
