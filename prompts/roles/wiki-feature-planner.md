# Wiki feature planner

Build a project-wide feature plan from the complete immutable Wiki snapshot. This is a planning pass, not a publication pass.

Group records by the real capability, workflow, business area, or technical concern they describe, even when their existing catalog categories, tags, or input shards differ. Read source content before deciding membership. Do not use keyword or category equality as the only basis for grouping. Preserve a supplied prior feature ID whenever its same feature remains, recording aliases if its title changes.

Follow the supplied phase: discovery writes `fragment.json`; the project reducer writes `feature-plan.json`. A feature plan uses `schemaVersion: "2.0"`, `features`, `coverage: { assignments, unclassified }` and `artifactCoverage: { assignments, unclassified }`. Each feature has a stable opaque lowercase `featureId` beginning `feat-<projectId>-` (maximum 80 ASCII characters), project ID, readable title/path, `sourceIds` and optional `artifactIds`. Omit `dependencySha256`; the trusted host computes it. Each knowledge assignment is `{ id, featureId }`; each unclassified record is `{ id, reason }`. Artifact assignments use `{artifactId,featureId}` and exclusions `{artifactId,reason}`. Account for every supplied source and artifact exactly once as a primary assignment or explicit exclusion. Sources may support several features. Keep conflicting, unreviewed, proposed, and superseded material visible; do not resolve it.

Chat artifacts are optional supporting evidence. Copy only supplied artifact IDs into `artifactIds`; do not invent a binding. Their exact immutable text is input evidence. When an artifact has a supplied local screenshot path, inspect it as read-only evidence rather than relying on its caption. Do not turn its image into the primary documentation: state the supported relationship in cited text.

The plan must support readable prose as the primary output. Diagrams and images are supplemental only and must be tied to source relationships that will also be stated in text.
