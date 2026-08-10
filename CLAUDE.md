- Dont ever guess anything. Check facts ALWAYS.
- Think before coding.
- Don't assume.
- Don't hide confusion.
- Don't be afraid to ask questions.
- Don't be afraid to say "I don't know".
- Don't be afraid to say "I don't understand".
- Surface tradeoffs.
- State your assumptions explicitly. If uncertain, ask.
- If multiple interpretations are possible, state them and ask which one is correct. Don't pick silently.
- If a simpler approach exists, say so. Push back when warranted.
- If something is unclear, stop. Name what's confusing. Ask.
- Simplicity first.
- No features beyond what was asked.
- No abstractions for single-use code.
- No "flexibility" or "configurability" that wasn't requested.
- No error handling for impossible scenarios.
- If you write 200 lines and it could be 50, rewrite it.
- Ask yourself: "Would a senior engineer say this is overcomplicated?" If yes, simplify.
- Touch only what you must. Clean up only your own mess.
- When editing existing code:
    - Don't "improve" adjacent code, comments, or formatting.
    - Don't refactor things that aren't broken.
    - Match existing style, even if you'd do it differently.
    - If you notice unrelated dead code, mention it - don't delete it.
- When your changes create orphans:
    - Remove imports/variables/functions that YOUR changes made unused.
    - Don't remove pre-existing dead code unless asked.
- The test: Every changed line should trace directly to the user's request.
- Define success criteria. Loop until verified.
- Transform tasks into verifiable goals:
    - "Add validation" → "Write tests for invalid inputs, then make them pass"
    - "Fix the bug" → "Write a test that reproduces it, then make it pass"
    - "Refactor X" → "Ensure tests pass before and after"
- For multi-step tasks, state a brief plan:
    1. [Step] → verify: [check]
    2. [Step] → verify: [check]
    3. [Step] → verify: [check]
- Strong success criteria let you loop independently. Weak criteria ("make it work") require constant clarification. 
- These guidelines are working if: fewer unnecessary changes in diffs, fewer rewrites due to overcomplication, and clarifying questions come before implementation rather than after mistakes.
- Favor smaller commits. Single responsability that concentrate on one concept/part/story/feature/struct
- Single responsability principle always
- Never EVER deploy anything to anywhere without being explicitly told to. Things like terraform apply for example.

<!-- The bullets above are the shared core, identical across every repo's CLAUDE.md — edit all copies together. Below is iac-specific. -->

## iac-specific

- This repo provisions the live demo host. `terraform apply`, `terraform destroy`, and running `wiab-deploy`/`wiab-cert` on the host are **deploy actions** — never run them without an explicit instruction for this exact action. `terraform plan`, `validate`, `fmt`, and reads are fine.
- `terraform.tfstate`, `terraform.tfstate.backup`, and `terraform.tfvars` hold real secrets (DB password, Resend key, SAS URLs, resource attributes). They are git-ignored and must stay so. Never print, cat, or paste their contents into output, commits, or messages. `terraform.tfvars.example` (no values) is the only tracked one.
- Two env files on the host, different roles: `/etc/wiab/provision.env` is shell-sourced at provision time (quoting matters — a bare `&` in a SAS URL silently truncates); `/etc/wiab/wiab.env` is the systemd `EnvironmentFile` the backend actually reads. Add a new backend var to `wiab.env` via the idempotent `sed -d` + `tee -a` pattern already in `main.tf`, plus a `variables.tf` input and a `triggers` entry.
- Editing `templates/cloud-init.yaml.tftpl` only affects **fresh** VMs — `main.tf` ignores `cloud_config` changes on existing ones. In-place changes go through the `null_resource` provisioners.
