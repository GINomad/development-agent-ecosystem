# Role prompts and shared skills

Choose a role to inspect its instructions and open the skills assigned to it. The host reads `promptPaths` and `skillPaths` from [the shared profile](../config/agents.json). The task context determines which of these skills apply. Local project knowledge and private skills stay on the operator’s computer.

[Orchestrator](#orchestrator) · [Knowledge Keeper](#knowledge-keeper) · [Wiki Curator](#wiki-curator) · [Requirements Analyst](#requirements-analyst) · [Developer](#developer) · [Reviewer](#reviewer) · [Review Verifier](#review-verifier) · [Pipeline Monitor](#pipeline-monitor) · [Health Check](#health-check)

All nine roles must use [Humanizer](engineering-skills.md#writing-for-people) for English and Russian prose, including questions and requests for approval. Select the language for each output.

Ordinary chats use [find-project-knowledge](../plugins/development-agent-ecosystem/skills/find-project-knowledge/SKILL.md) for read-only discovery. Managed roles use their own task sessions. The [Windows compatibility prompt](../prompts/common/os-policy-compatibility.md) applies only when that execution profile is enabled.

## Orchestrator

**Prompts**

[evidence-first.md](../prompts/common/evidence-first.md) · [task-protocol.md](../prompts/common/task-protocol.md) · [approval-boundaries.md](../prompts/common/approval-boundaries.md) · [orchestrator.md](../prompts/roles/orchestrator.md)

**Available skills**

- [humanizer](../plugins/development-agent-ecosystem/skills/humanizer/SKILL.md)
- [humanizer-ru](../plugins/development-agent-ecosystem/skills/humanizer-ru/SKILL.md)
- [coordinate-delivery](../plugins/development-agent-ecosystem/skills/coordinate-delivery/SKILL.md)
- [apply-engineering-principles](../plugins/development-agent-ecosystem/skills/apply-engineering-principles/SKILL.md)

## Knowledge Keeper

**Prompts**

[evidence-first.md](../prompts/common/evidence-first.md) · [task-protocol.md](../prompts/common/task-protocol.md) · [approval-boundaries.md](../prompts/common/approval-boundaries.md) · [knowledge-keeper.md](../prompts/roles/knowledge-keeper.md)

**Available skills**

- [humanizer](../plugins/development-agent-ecosystem/skills/humanizer/SKILL.md)
- [humanizer-ru](../plugins/development-agent-ecosystem/skills/humanizer-ru/SKILL.md)
- [keep-task-knowledge](../plugins/development-agent-ecosystem/skills/keep-task-knowledge/SKILL.md)
- [apply-engineering-principles](../plugins/development-agent-ecosystem/skills/apply-engineering-principles/SKILL.md)
- [develop-dotnet](../plugins/development-agent-ecosystem/skills/develop-dotnet/SKILL.md)
- [develop-javascript-typescript](../plugins/development-agent-ecosystem/skills/develop-javascript-typescript/SKILL.md)
- [develop-react](../plugins/development-agent-ecosystem/skills/develop-react/SKILL.md)
- [architecture-and-pattern-selection](../plugins/development-agent-ecosystem/skills/architecture-and-pattern-selection/SKILL.md)
- [design-patterns](../plugins/development-agent-ecosystem/skills/design-patterns/SKILL.md)
- [develop-angular](../plugins/development-agent-ecosystem/skills/develop-angular/SKILL.md)
- [api-and-interface-design](../plugins/development-agent-ecosystem/skills/api-and-interface-design/SKILL.md)
- [domain-modeling](../plugins/development-agent-ecosystem/skills/domain-modeling/SKILL.md)
- [architecture-decision-records](../plugins/development-agent-ecosystem/skills/architecture-decision-records/SKILL.md)
- [data-access-and-database-design](../plugins/development-agent-ecosystem/skills/data-access-and-database-design/SKILL.md)
- [messaging-and-reliability](../plugins/development-agent-ecosystem/skills/messaging-and-reliability/SKILL.md)
- [testing-and-observability](../plugins/development-agent-ecosystem/skills/testing-and-observability/SKILL.md)
- [numerical-calculation-safety](../plugins/development-agent-ecosystem/skills/numerical-calculation-safety/SKILL.md)

## Wiki Curator

**Prompts**

[evidence-first.md](../prompts/common/evidence-first.md) · [approval-boundaries.md](../prompts/common/approval-boundaries.md) · [wiki-curator.md](../prompts/roles/wiki-curator.md)

**Available skills**

- [humanizer](../plugins/development-agent-ecosystem/skills/humanizer/SKILL.md)
- [humanizer-ru](../plugins/development-agent-ecosystem/skills/humanizer-ru/SKILL.md)
- [analyze-requirements](../plugins/development-agent-ecosystem/skills/analyze-requirements/SKILL.md)
- [keep-task-knowledge](../plugins/development-agent-ecosystem/skills/keep-task-knowledge/SKILL.md)
- [architecture-and-pattern-selection](../plugins/development-agent-ecosystem/skills/architecture-and-pattern-selection/SKILL.md)

## Requirements Analyst

**Prompts**

[evidence-first.md](../prompts/common/evidence-first.md) · [task-protocol.md](../prompts/common/task-protocol.md) · [requirements-analyst.md](../prompts/roles/requirements-analyst.md)

**Available skills**

- [humanizer](../plugins/development-agent-ecosystem/skills/humanizer/SKILL.md)
- [humanizer-ru](../plugins/development-agent-ecosystem/skills/humanizer-ru/SKILL.md)
- [analyze-requirements](../plugins/development-agent-ecosystem/skills/analyze-requirements/SKILL.md)
- [apply-engineering-principles](../plugins/development-agent-ecosystem/skills/apply-engineering-principles/SKILL.md)
- [develop-dotnet](../plugins/development-agent-ecosystem/skills/develop-dotnet/SKILL.md)
- [develop-javascript-typescript](../plugins/development-agent-ecosystem/skills/develop-javascript-typescript/SKILL.md)
- [develop-react](../plugins/development-agent-ecosystem/skills/develop-react/SKILL.md)
- [architecture-and-pattern-selection](../plugins/development-agent-ecosystem/skills/architecture-and-pattern-selection/SKILL.md)
- [design-patterns](../plugins/development-agent-ecosystem/skills/design-patterns/SKILL.md)
- [develop-angular](../plugins/development-agent-ecosystem/skills/develop-angular/SKILL.md)
- [api-and-interface-design](../plugins/development-agent-ecosystem/skills/api-and-interface-design/SKILL.md)
- [domain-modeling](../plugins/development-agent-ecosystem/skills/domain-modeling/SKILL.md)
- [architecture-decision-records](../plugins/development-agent-ecosystem/skills/architecture-decision-records/SKILL.md)
- [data-access-and-database-design](../plugins/development-agent-ecosystem/skills/data-access-and-database-design/SKILL.md)
- [messaging-and-reliability](../plugins/development-agent-ecosystem/skills/messaging-and-reliability/SKILL.md)
- [testing-and-observability](../plugins/development-agent-ecosystem/skills/testing-and-observability/SKILL.md)
- [numerical-calculation-safety](../plugins/development-agent-ecosystem/skills/numerical-calculation-safety/SKILL.md)

## Developer

**Prompts**

[evidence-first.md](../prompts/common/evidence-first.md) · [task-protocol.md](../prompts/common/task-protocol.md) · [approval-boundaries.md](../prompts/common/approval-boundaries.md) · [developer.md](../prompts/roles/developer.md)

**Available skills**

- [humanizer](../plugins/development-agent-ecosystem/skills/humanizer/SKILL.md)
- [humanizer-ru](../plugins/development-agent-ecosystem/skills/humanizer-ru/SKILL.md)
- [implement-approved-plan](../plugins/development-agent-ecosystem/skills/implement-approved-plan/SKILL.md)
- [apply-engineering-principles](../plugins/development-agent-ecosystem/skills/apply-engineering-principles/SKILL.md)
- [develop-dotnet](../plugins/development-agent-ecosystem/skills/develop-dotnet/SKILL.md)
- [develop-javascript-typescript](../plugins/development-agent-ecosystem/skills/develop-javascript-typescript/SKILL.md)
- [develop-react](../plugins/development-agent-ecosystem/skills/develop-react/SKILL.md)
- [architecture-and-pattern-selection](../plugins/development-agent-ecosystem/skills/architecture-and-pattern-selection/SKILL.md)
- [design-patterns](../plugins/development-agent-ecosystem/skills/design-patterns/SKILL.md)
- [develop-angular](../plugins/development-agent-ecosystem/skills/develop-angular/SKILL.md)
- [api-and-interface-design](../plugins/development-agent-ecosystem/skills/api-and-interface-design/SKILL.md)
- [domain-modeling](../plugins/development-agent-ecosystem/skills/domain-modeling/SKILL.md)
- [architecture-decision-records](../plugins/development-agent-ecosystem/skills/architecture-decision-records/SKILL.md)
- [data-access-and-database-design](../plugins/development-agent-ecosystem/skills/data-access-and-database-design/SKILL.md)
- [messaging-and-reliability](../plugins/development-agent-ecosystem/skills/messaging-and-reliability/SKILL.md)
- [testing-and-observability](../plugins/development-agent-ecosystem/skills/testing-and-observability/SKILL.md)
- [numerical-calculation-safety](../plugins/development-agent-ecosystem/skills/numerical-calculation-safety/SKILL.md)

## Reviewer

**Prompts**

[evidence-first.md](../prompts/common/evidence-first.md) · [task-protocol.md](../prompts/common/task-protocol.md) · [approval-boundaries.md](../prompts/common/approval-boundaries.md) · [reviewer.md](../prompts/roles/reviewer.md)

**Available skills**

- [humanizer](../plugins/development-agent-ecosystem/skills/humanizer/SKILL.md)
- [humanizer-ru](../plugins/development-agent-ecosystem/skills/humanizer-ru/SKILL.md)
- [review-against-requirements](../plugins/development-agent-ecosystem/skills/review-against-requirements/SKILL.md)
- [azure-pr-review-monitor](../plugins/development-agent-ecosystem/skills/azure-pr-review-monitor/SKILL.md)
- [apply-engineering-principles](../plugins/development-agent-ecosystem/skills/apply-engineering-principles/SKILL.md)
- [develop-dotnet](../plugins/development-agent-ecosystem/skills/develop-dotnet/SKILL.md)
- [develop-javascript-typescript](../plugins/development-agent-ecosystem/skills/develop-javascript-typescript/SKILL.md)
- [develop-react](../plugins/development-agent-ecosystem/skills/develop-react/SKILL.md)
- [architecture-and-pattern-selection](../plugins/development-agent-ecosystem/skills/architecture-and-pattern-selection/SKILL.md)
- [design-patterns](../plugins/development-agent-ecosystem/skills/design-patterns/SKILL.md)
- [develop-angular](../plugins/development-agent-ecosystem/skills/develop-angular/SKILL.md)
- [api-and-interface-design](../plugins/development-agent-ecosystem/skills/api-and-interface-design/SKILL.md)
- [domain-modeling](../plugins/development-agent-ecosystem/skills/domain-modeling/SKILL.md)
- [architecture-decision-records](../plugins/development-agent-ecosystem/skills/architecture-decision-records/SKILL.md)
- [data-access-and-database-design](../plugins/development-agent-ecosystem/skills/data-access-and-database-design/SKILL.md)
- [messaging-and-reliability](../plugins/development-agent-ecosystem/skills/messaging-and-reliability/SKILL.md)
- [testing-and-observability](../plugins/development-agent-ecosystem/skills/testing-and-observability/SKILL.md)
- [numerical-calculation-safety](../plugins/development-agent-ecosystem/skills/numerical-calculation-safety/SKILL.md)

## Review Verifier

**Prompts**

[evidence-first.md](../prompts/common/evidence-first.md) · [task-protocol.md](../prompts/common/task-protocol.md) · [approval-boundaries.md](../prompts/common/approval-boundaries.md) · [review-verifier.md](../prompts/roles/review-verifier.md)

**Available skills**

- [humanizer](../plugins/development-agent-ecosystem/skills/humanizer/SKILL.md)
- [humanizer-ru](../plugins/development-agent-ecosystem/skills/humanizer-ru/SKILL.md)
- [verify-review-findings](../plugins/development-agent-ecosystem/skills/verify-review-findings/SKILL.md)
- [apply-engineering-principles](../plugins/development-agent-ecosystem/skills/apply-engineering-principles/SKILL.md)
- [develop-dotnet](../plugins/development-agent-ecosystem/skills/develop-dotnet/SKILL.md)
- [develop-javascript-typescript](../plugins/development-agent-ecosystem/skills/develop-javascript-typescript/SKILL.md)
- [develop-react](../plugins/development-agent-ecosystem/skills/develop-react/SKILL.md)
- [architecture-and-pattern-selection](../plugins/development-agent-ecosystem/skills/architecture-and-pattern-selection/SKILL.md)
- [design-patterns](../plugins/development-agent-ecosystem/skills/design-patterns/SKILL.md)
- [develop-angular](../plugins/development-agent-ecosystem/skills/develop-angular/SKILL.md)
- [api-and-interface-design](../plugins/development-agent-ecosystem/skills/api-and-interface-design/SKILL.md)
- [domain-modeling](../plugins/development-agent-ecosystem/skills/domain-modeling/SKILL.md)
- [architecture-decision-records](../plugins/development-agent-ecosystem/skills/architecture-decision-records/SKILL.md)
- [data-access-and-database-design](../plugins/development-agent-ecosystem/skills/data-access-and-database-design/SKILL.md)
- [messaging-and-reliability](../plugins/development-agent-ecosystem/skills/messaging-and-reliability/SKILL.md)
- [testing-and-observability](../plugins/development-agent-ecosystem/skills/testing-and-observability/SKILL.md)
- [numerical-calculation-safety](../plugins/development-agent-ecosystem/skills/numerical-calculation-safety/SKILL.md)

## Pipeline Monitor

**Prompts**

[evidence-first.md](../prompts/common/evidence-first.md) · [task-protocol.md](../prompts/common/task-protocol.md) · [approval-boundaries.md](../prompts/common/approval-boundaries.md) · [pipeline-monitor.md](../prompts/roles/pipeline-monitor.md)

**Available skills**

- [humanizer](../plugins/development-agent-ecosystem/skills/humanizer/SKILL.md)
- [humanizer-ru](../plugins/development-agent-ecosystem/skills/humanizer-ru/SKILL.md)
- [monitor-delivery-pipelines](../plugins/development-agent-ecosystem/skills/monitor-delivery-pipelines/SKILL.md)
- [azure-pipeline-monitor](../plugins/development-agent-ecosystem/skills/azure-pipeline-monitor/SKILL.md)

## Health Check

**Prompts**

[evidence-first.md](../prompts/common/evidence-first.md) · [task-protocol.md](../prompts/common/task-protocol.md) · [approval-boundaries.md](../prompts/common/approval-boundaries.md) · [health-check.md](../prompts/roles/health-check.md)

**Available skills**

- [humanizer](../plugins/development-agent-ecosystem/skills/humanizer/SKILL.md)
- [humanizer-ru](../plugins/development-agent-ecosystem/skills/humanizer-ru/SKILL.md)
- [diagnose-agent-health](../plugins/development-agent-ecosystem/skills/diagnose-agent-health/SKILL.md)
