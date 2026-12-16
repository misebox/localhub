import { Button } from "../ui";

export function FileButton(props: { isBusy: boolean; onPick: (files: File[]) => void }) {
  let input: HTMLInputElement | undefined;
  return (
    <>
      <input
        ref={(element) => (input = element)}
        type="file"
        multiple
        hidden
        onChange={(event) => {
          props.onPick([...(event.currentTarget.files ?? [])]);
          event.currentTarget.value = "";
        }}
      />
      <Button size="sm" variant="ghost" loading={props.isBusy} onClick={() => input?.click()}>
        Attach files
      </Button>
    </>
  );
}
