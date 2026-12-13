import { Suspense } from "react";
import { ProjectConsole } from "@/features/project-console";

/** Route only. The screen lives in the feature; it reads the URL, so it is rendered
 * inside a Suspense boundary. */
export default function ProjectConsolePage() {
  return (
    <Suspense>
      <ProjectConsole />
    </Suspense>
  );
}
