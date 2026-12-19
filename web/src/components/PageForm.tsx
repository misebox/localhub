import type { JSX } from "@solidjs/web";
import { createTask } from "../item/createTask.ts";
import { Button } from "../ui";
import { ErrorText } from "./ErrorText.tsx";

interface PageFormProps {
  submitLabel: string;
  isDisabled?: boolean;
  children: JSX.Element;
  /** Beside the fields, below them on a narrow screen. */
  side?: JSX.Element;
  /** Buttons after the submit button. */
  actions?: JSX.Element;
  /** A failed promise keeps the fields and shows the error. */
  onSubmit: () => Promise<void>;
}

/** The fields of a page and the button that sends them. Ctrl or Cmd + Enter sends them too. */
export function PageForm(props: PageFormProps) {
  const submission = createTask();

  async function submit(): Promise<void> {
    if (!props.isDisabled) await submission.run(() => props.onSubmit());
  }

  return (
    <form
      class="page-form"
      onSubmit={(event) => {
        event.preventDefault();
        void submit();
      }}
      onKeyDown={(event) => {
        if (event.key !== "Enter" || !(event.metaKey || event.ctrlKey)) return;
        event.preventDefault();
        void submit();
      }}
    >
      <div class="item-columns">
        <div class="fields">
          {props.children}
          <ErrorText message={submission.error()} />
          <div class="form-actions">
            <Button
              type="submit"
              variant="primary"
              disabled={props.isDisabled}
              loading={submission.isBusy()}
            >
              {props.submitLabel}
            </Button>
            {props.actions}
          </div>
        </div>
        <aside class="side">{props.side}</aside>
      </div>
    </form>
  );
}
