export const FILE = { name: 'Syllabus-PHYS210.pdf', path: '~/Documents/School/PHYS 210', size: '412 KB', pages: 6 };

export const PAGES = [
  [
    { id: 'p1-t', k: 'title', text: 'PHYS 210 · Thermal Physics' },
    { id: 'p1-s', k: 'sub', text: 'Fall 2026 · Department of Physics and Astronomy' },
    { id: 'p1-i', k: 'kv', rows: [['Instructor', 'Dr. Ana Ruiz · aruiz@phas.ubc.ca'], ['Lectures', 'Mon, Wed, Fri 10:00–10:50 · Hennings 201'], ['Office hours', 'Tue 14:00–15:30 · Hennings 318'], ['Labs', 'Thu 14:00–16:50 · Hebb 12, from Sep 18'], ['Textbook', 'Schroeder, An Introduction to Thermal Physics']] },
    { id: 'p1-c', k: 'h', text: 'Contacting the teaching team' },
    { id: 'p1-c2', k: 'p', text: 'Post questions about course material on Piazza so everyone benefits. Email the instructor only for personal matters, with “PHYS 210” in the subject line. Expect a reply within two working days.' },
  ],
  [
    { id: 'p2-h', k: 'h', text: 'Course description' },
    { id: 'p2-d', k: 'p', text: 'Temperature, heat and work; the first and second laws of thermodynamics; entropy; heat engines and refrigerators; free energy and chemical equilibrium; an introduction to statistical mechanics through the Boltzmann factor.' },
    { id: 'p2-g', k: 'h', text: 'Learning goals' },
    { id: 'p2-l', k: 'ul', items: ['Apply the first law to quasistatic and irreversible processes.', 'Compute entropy changes along any reversible path.', 'Derive the efficiency limit of heat engines and refrigerators.', 'Use the Boltzmann factor to find average energies and heat capacities.', 'Estimate quantities to an order of magnitude and check units.'] },
    { id: 'p2-p', k: 'h', text: 'Prerequisites' },
    { id: 'p2-p2', k: 'p', text: 'PHYS 157 or PHYS 170, and MATH 101. MATH 221 may be taken at the same time.' },
  ],
  [
    { id: 'p3-h', k: 'h', text: 'Assessment' },
    { id: 'p3-a', k: 'table', head: ['Component', 'Weight', 'Notes'], rows: [['Assignments (8)', '20%', '2.5% each, lowest one dropped'], ['Lab reports (4)', '15%', 'Submitted on Canvas'], ['Midterm 1', '20%', 'Nov 4, in class'], ['Final exam', '40%', 'Cumulative, December exam period'], ['Participation', '5%', 'In-class questions']] },
    { id: 'p3-pass', k: 'p', text: 'To pass the course you must pass the final exam (50% or higher) and have an overall grade of at least 50%.' },
    { id: 'p3-g', k: 'h', text: 'Grade scale' },
    { id: 'p3-s', k: 'p', text: 'A+ 90–100 · A 85–89 · A− 80–84 · B+ 76–79 · B 72–75 · B− 68–71 · C+ 64–67 · C 60–63 · C− 55–59 · D 50–54 · F below 50' },
  ],
  [
    { id: 'p4-h', k: 'h', text: 'Schedule' },
    { id: 'p4-w1', k: 'row', when: 'Sep 2–5', what: 'Temperature, ideal gases · Ch. 1' },
    { id: 'p4-w3', k: 'row', when: 'Sep 15–19', what: 'First law, heat capacity · Ch. 1 · Labs begin Sep 18' },
    { id: 'p4-a1', k: 'row', when: 'Sep 23', what: 'Assignment 01 due, 23:59' },
    { id: 'p4-w5', k: 'row', when: 'Sep 29–Oct 3', what: 'Entropy and the second law · Ch. 2–3' },
    { id: 'p4-l2', k: 'row', when: 'Oct 7', what: 'Lab 02 report due, 23:59' },
    { id: 'p4-w7', k: 'row', when: 'Oct 13–17', what: 'Heat engines, Carnot cycle · Ch. 4' },
    { id: 'p4-a4', k: 'row', when: 'Oct 21', what: 'Assignment 04 due, 23:59 · resubmit until Oct 30' },
    { id: 'p4-w9', k: 'row', when: 'Oct 27–31', what: 'Free energy · Ch. 5' },
    { id: 'p4-mt', k: 'row', when: 'Nov 4', what: 'Midterm 1, in class, 50 minutes · Ch. 1–6' },
    { id: 'p4-w11', k: 'row', when: 'Nov 10–14', what: 'Boltzmann factor · Ch. 6' },
    { id: 'p4-l4', k: 'row', when: 'Nov 18', what: 'Lab 04 report due, 23:59' },
    { id: 'p4-w13', k: 'row', when: 'Nov 24–Dec 3', what: 'Quantum statistics, review · Ch. 7' },
    { id: 'p4-fx', k: 'row', when: 'Dec 9', what: 'Final exam, 08:30, Osborne Centre · all chapters' },
  ],
  [
    { id: 'p5-h', k: 'h', text: 'Course policies' },
    { id: 'p5-late', k: 'p', text: 'Late assignments lose 10% of their mark for each day late, up to three days. After three days they receive zero. Lab reports are not accepted late.' },
    { id: 'p5-drop', k: 'p', text: 'Your lowest assignment mark is dropped automatically, so one missed assignment does not need an excuse.' },
    { id: 'p5-sheet', k: 'p', text: 'For Midterm 1 and the final you may bring one letter-size formula sheet, handwritten or typed, both sides. Calculators without text storage are allowed.' },
    { id: 'p5-miss', k: 'p', text: 'If you miss Midterm 1 for an illness or emergency, tell the instructor within 48 hours. Its weight moves to the final exam. There is no make-up midterm.' },
    { id: 'p5-regrade', k: 'p', text: 'Regrade requests must be made in writing within 7 days of the work being returned. The whole submission may be regraded.' },
  ],
  [
    { id: 'p6-h', k: 'h', text: 'Academic integrity' },
    { id: 'p6-i', k: 'p', text: 'You may discuss assignments with classmates, but each submission must be written in your own words. List anyone you worked with at the top of the first page. Using AI tools to generate answers you submit counts as misconduct; using them to study and check your understanding does not.' },
    { id: 'p6-acc', k: 'h', text: 'Accommodations' },
    { id: 'p6-a', k: 'p', text: 'Students registered with the Centre for Accessibility receive their accommodations automatically. Send the instructor your letter in the first two weeks.' },
    { id: 'p6-r', k: 'h', text: 'Resources' },
    { id: 'p6-rl', k: 'ul', items: ['Physics Help Centre, Hennings 200, Mon–Thu 12:00–17:00', 'Recorded lectures on Canvas within 24 hours', 'Past midterms with solutions under Canvas › Files › Exams'] },
  ],
];

export const EXPLAIN = {
  'p5-late': 'Each day late costs 10% of that assignment’s mark, for up to three days; on day four it becomes a zero. A 90% assignment handed in one day late counts as 80%. Lab reports get no grace period.',
  'p5-sheet': 'One letter-size sheet, both sides, handwritten or typed, for both the midterm and the final. Your “First and second law” note is a good start for it.',
  'p5-miss': 'Miss the midterm with a documented reason and tell Dr. Ruiz within 48 hours: the 20% moves onto the final, which would then be worth 60%. There is no make-up exam.',
  'p3-pass': 'Two conditions: at least 50% on the final itself, and at least 50% overall. A strong term grade can’t carry a failed final.',
  'p6-i': 'Talking problems through with classmates is fine if you write your own answers and list who you worked with. Using AI to write submitted answers is misconduct; using it to study, like this, is allowed.',
  'p4-mt': 'Tuesday, November 4, during the normal lecture slot, 50 minutes, chapters 1 to 6. That’s in 12 days.',
  'p3-a': 'Assignments 20%, labs 15%, Midterm 1 20%, final 40%, participation 5%. The final is the largest single piece.',
};

export const QA = {
  mid: { q: 'When is the midterm and what does it cover?', pages: [3, 4, 5],
    a: [['Midterm 1 is on Tuesday, November 4, in class, for 50 minutes. It covers chapters 1 to 6.'], ['p4-mt', 4], [' It’s worth 20% of your grade'], ['p3-a', 3], [', and you can bring one formula sheet, both sides.'], ['p5-sheet', 5], [' If you miss it with a documented reason, its weight moves to the final.'], ['p5-miss', 5]] },
  grade: { q: 'How is the grade calculated?', pages: [3, 5],
    a: [['Assignments are 20% (8 of them, lowest dropped), lab reports 15%, Midterm 1 20%, the final 40% and participation 5%.'], ['p3-a', 3], [' One catch: you have to score at least 50% on the final itself to pass.'], ['p3-pass', 3]] },
  late: { q: 'What’s the late policy?', pages: [5],
    a: [['Assignments lose 10% per day late for up to three days, then get zero. Lab reports aren’t accepted late at all.'], ['p5-late', 5], [' Your lowest assignment is dropped, so one missed assignment won’t cost you anything.'], ['p5-drop', 5]] },
  annotate: { q: 'Highlight the graded deadlines', pages: [4], edit: true,
    a: [['I found 6 graded deadlines on page 4: two assignments, two lab reports, the midterm and the final.'], ['p4-mt', 4], [' I can highlight them and add a note listing them on page 1. Your original stays as it is; the highlights go into a copy saved next to it.']] },
};

export const EDIT_PIDS = ['p4-a1', 'p4-l2', 'p4-a4', 'p4-mt', 'p4-l4', 'p4-fx'];
export const STICKY = 'Graded deadlines · Sep 23 A01 · Oct 7 Lab 02 · Oct 21 A04 · Nov 4 Midterm · Nov 18 Lab 04 · Dec 9 Final';
