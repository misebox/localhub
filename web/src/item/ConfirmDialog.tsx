import type { JSX } from "@solidjs/web";
import { ErrorText } from "../components/ErrorText.tsx";
import { Button, Dialog, DialogBody, DialogFooter, DialogHeader } from "../ui";
import { createTask } from "./createTask.ts";

interface ConfirmDialogProps {
  open: boolean;
  title: string;
  confirmLabel: string;
  variant?: "primary" | "danger";
  isDisabled?: boolean;
  children: JSX.Element;
  /** The dialog closes when it succeeds and shows the error when it fails. */
  onConfirm: () => Promise<void>;
  onClose: () => void;
}

export function ConfirmDialog(props: ConfirmDialogProps) {
  const task = createTask();

  async function confirm(): Promise<void> {
    if (props.isDisabled) return;
    if (await task.run(() => props.onConfirm())) props.onClose();
  }

  return (
    <Dialog open={props.open} onClose={() => props.onClose()} size="sm">
      <form
        onSubmit={(event) => {
          event.preventDefault();
          void confirm();
        }}
      >
        <DialogHeader>{props.title}</DialogHeader>
        <DialogBody>
          {props.children}
          <ErrorText message={task.error()} />
        </DialogBody>
        <DialogFooter>
          <Button onClick={() => props.onClose()}>Cancel</Button>
          <Button
            type="submit"
            variant={props.variant ?? "primary"}
            disabled={props.isDisabled}
            loading={task.isBusy()}
          >
            {props.confirmLabel}
          </Button>
        </DialogFooter>
      </form>
    </Dialog>
  );
}
