# Stillpoint: Designing a Practice of Deep Work

Stillpoint is a macOS app designed to help people make focused work a deliberate part of their day. It brings together goals, daily planning, a schedule, focus sessions, and a shutdown ritual in an experience intended to feel at home on the Mac.

This case study describes the product and the rationale behind its current design. The intended audience and expected benefits are working hypotheses, not findings from user research.

# The opportunity

People doing demanding work must make room for it among meetings, messages, and other obligations. Knowing what matters is only the first step: they also need to choose a task, decide when to work on it, begin, and leave the day with a clear sense of what comes next.

Stillpoint is aimed at people who want a more intentional way to organize that cycle on their Mac. A writer might use it to reserve time for a draft; a designer might use it to make progress on a complex project. These are illustrative use cases, not observed customer segments.

# The product idea

**Help people turn an intention to focus into a repeatable daily practice.**

Stillpoint connects the moments before, during, and after focused work. Goals provide direction; a daily plan and schedule make the work concrete; a timer supports a session; and a shutdown checklist helps the user finish the day deliberately. Its menu bar presence and macOS-inspired design keep the experience close to the workspace where that work happens.

# The influence of Deep Work

In *Deep Work*, Cal Newport describes deep work as concentrated, distraction-free effort on cognitively demanding tasks. He argues for making time for it through deliberate scheduling, routines, and a conscious approach to shallow obligations. His discussion also includes shutdown routines that mark the end of the workday. [Newport’s annotated overview](https://calnewport.com/the-book-facebook-doesnt-want-you-to-read/)

Stillpoint applies selected ideas from the book to a practical workflow. Its strongest connections are the scheduled focus block, a repeatable session, and a deliberate shutdown. It does not determine whether a task is genuinely deep or prevent distractions in other apps. Stillpoint is an independent interpretation, not a product endorsed by Cal Newport.

# Key product decisions

## Connect the session to a purpose

Goals organize related tasks; the daily plan surfaces the work selected for today. The focus area keeps the selected task visible beside the timer.

The decision gives a session context. Someone can see what they intend to work on and how that task relates to a wider goal. It also leaves the judgment of what deserves focused attention with the person doing the work.

## Give focused work a place in the day

The schedule presents events on a timeline and shows what is happening now or coming next. A user can set aside a block for focused work alongside other commitments.

This makes the time commitment concrete and helps expose scheduling tradeoffs. A planned block is an intention, though: the app does not guarantee that it will remain uninterrupted.

## Support different ways to begin

A selected task can be timed with either a stopwatch or a countdown. Recurring tasks can return as part of a regular practice.

The two timer modes support both open-ended work and sessions with a defined duration. Starting the timer marks a transition from planning to doing, while recurrence reduces the need to recreate a routine. Recorded time is a measure of duration, not proof of concentration or quality.

## Make progress visible with care

Daily and weekly goals, progress indicators, and task time summaries show recorded effort. A manual penalty control can adjust focus totals.

The product gives people a way to reflect on consistency over time. The tradeoff is that a number can become a target in itself, and penalties may feel motivating to some people and discouraging to others. The value and effect of those controls need to be tested with users.

## Make stopping part of the workflow

An editable shutdown checklist provides a repeatable way to review work, capture loose tasks, choose tomorrow’s priority, and close the workspace.

This turns the end of the day into an intentional transition. It reflects Newport’s argument for shutdown routines and gives unfinished work a place to be recorded. Whether the checklist helps users disconnect is a question for research.

## Fit naturally into macOS

Stillpoint was designed to feel at home on the Mac. It uses system typography, rounded surfaces, a restrained palette, and a glass treatment that responds to the desktop. Its appearance follows the system’s light and dark settings, while the menu bar and familiar keyboard shortcuts make it accessible within the existing workspace.

This choice aims to make the app feel familiar and composed without pulling attention away from the task. It also creates a design responsibility: glass, contrast, and hierarchy need to remain legible across appearances and desktop backgrounds.

# An illustrative day

A designer chooses a task connected to a project goal and adds time for it to the schedule. When the block arrives, they select the task and start a countdown. Later, they review the time recorded for the work. Before finishing, they use the shutdown checklist to capture what remains and identify a starting point for tomorrow.

This scenario shows the intended flow; it is not an observation from a user study.

# What success would look like

The product’s central hypothesis is that connecting planning, focus, and shutdown in a familiar Mac experience will make it easier for people to sustain an intentional work practice. That hypothesis remains to be validated.

A product evaluation could look at:

- **Activation:** Can a new user create or select a meaningful task and begin a first session without assistance?

- **Follow-through:** Do people schedule focused work and return to start sessions over several days?

- **Usefulness:** Do users report that the daily plan and selected task help them decide what to work on?

- **Boundaries:** Does the shutdown ritual help users feel ready to stop and resume the next day?

- **Quality of experience:** Are the interface and glass surfaces legible and comfortable in light and dark appearances? Do goals and penalties support reflection without creating unwanted pressure?

These are proposed measures and research questions, not reported results. Usage should be interpreted alongside interviews or observation: a longer session or more frequent logging alone would not demonstrate better work.

# Sources

Cal Newport, *Deep Work: Rules for Focused Success in a Distracted World* (2016). [Publisher’s overview](https://www.hachettebookgroup.com/titles/cal-newport/deep-work/9781455586660/); [Newport’s annotated overview](https://calnewport.com/the-book-facebook-doesnt-want-you-to-read/).

