# CKA Mock Exam, all 17 questions

17 questions, 100 points, **120 minutes**. The pass mark is 66%.

**Wait until the terminal says "Ready".** Then start.

### Rules
- Work from the `controlplane` terminal as root. Reach the worker with `ssh node01`, and leave it with `exit`.
- You may use the Kubernetes, Helm and Gateway API documentation, as in the real exam.
- **Do questions 1 and 2 first.** Until they are solved, no new Pod starts and the worker node is not available.
- After that, use any order. Skip what blocks you and come back later.
- Files you are asked to write go into `/root/answers/<question number>/`.

### Exam commands
| Command | What it does |
|---|---|
| `exam time` | shows the time left |
| `exam list` | lists questions and points |
| `exam check 3` | grades one question |
| `exam score` | grades everything |

For a realistic run, don't use `exam check` until the end. The last page has the solutions.

**Check your session time.** If your Killercoda session is shorter than 2 hours, it ends before the exam does, and your work is lost. In that case take Part 1 and Part 2 instead.
