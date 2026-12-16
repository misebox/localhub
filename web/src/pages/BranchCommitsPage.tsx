import { useLocation, useNavigate, useParams } from "@solidjs/router";
import { createMemo, Loading, Show } from "solid-js";
import { createRemote } from "../api/createRemote.ts";
import type { BranchCommits } from "../api/types.ts";
import { CommitList } from "../components/CommitList.tsx";
import { RefHeader } from "../components/RefHeader.tsx";
import { commitsHref } from "../paths.ts";
import { Pagination, Skeleton } from "../ui";

export function BranchCommitsPage() {
  const params = useParams<{ ref: string }>();
  const location = useLocation();
  const navigate = useNavigate();
  const page = createMemo(() => new URLSearchParams(location.search).get("page") ?? "1");
  const list = createRemote<BranchCommits>(
    () => `/api/commits?${new URLSearchParams({ ref: params.ref ?? "", page: page() })}`,
  );
  return (
    <Loading fallback={<Skeleton height="16rem" />}>
      <RefHeader branch={list().ref} tab="Commits" />
      <Show when={list().ref !== list().baseBranch}>
        <h2>Not in {list().baseBranch}</h2>
        <Show
          when={list().ownCommits.length > 0}
          fallback={<p class="muted">Every commit is in {list().baseBranch}.</p>}
        >
          <CommitList commits={list().ownCommits} />
        </Show>
        <h2>In {list().baseBranch}</h2>
      </Show>
      <CommitList commits={list().sharedCommits} />
      <Show when={list().total > list().perPage}>
        <footer class="list-footer">
          <span />
          <Pagination
            showPages
            page={list().page}
            totalPages={Math.ceil(list().total / list().perPage)}
            onChange={(next) => navigate(`${commitsHref(list().ref)}?page=${next}`)}
          />
        </footer>
      </Show>
    </Loading>
  );
}
