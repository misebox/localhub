import { errorMessage } from "../api/client.ts";
import { Alert, Button } from "../ui";

export function PageError(props: { error: unknown; onRetry: () => void }) {
  return (
    <Alert variant="danger">
      <p>{errorMessage(props.error)}</p>
      <Button size="sm" onClick={() => props.onRetry()}>
        Try again
      </Button>
    </Alert>
  );
}
