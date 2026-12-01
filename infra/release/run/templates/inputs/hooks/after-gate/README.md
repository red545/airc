Optional after-gate hooks: each `*.sh` here runs after the gate smokes and before the stage (pipeline-after-gate.sh),
with the release folder as cwd. Exit 0 = pass. Its exit lands in hook-<name>.exit, which the chain requires to be 0.
Example (release088's brief): a verdict over the gate smokes' evidence, `python3 flicker-gap.py gate-smokes`.
