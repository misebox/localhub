import { Alert, Button } from "../ui";

export function PageError(props: { error: unknown; onRetry: () => void }) {
  return (
    <Alert variant="danger">
      <p>{props.error instanceof Error ? props.error.message : String(props.error)}</p>
      <Button size="sm" onClick={() => props.onRetry()}>
        Try again
      </Button>
    </Alert>
  );
}
