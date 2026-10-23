"""An offline, deterministic replay benchmark for live computer use (Task A11).

The real ``LiveSession``, ``Reasoner`` (prompt building and reply parsing), ``Guard`` and
wire parser run unchanged against simulated Mac apps (``worlds``) that answer ``perceive``
and ``act`` like the app would, and a scripted, goal-driven model (``brain``) that reads
only the prompt it is sent. Latencies are modelled (``latency``) and spent on a virtual
clock (``virtual_clock``), so a task that would take minutes runs in well under a second
while every timing it reports is at real scale. Nothing touches the network, the screen,
input, the Keychain or the app.
"""
