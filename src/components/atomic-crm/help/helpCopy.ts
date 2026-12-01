export type HelpSection = {
  title: string;
  items: readonly string[];
};

export const HELP_SECTIONS: readonly HelpSection[] = [
  {
    title: "Where to start",
    items: [
      'Add your child. On the Dashboard, tap "Add a child". Use Documents to add the resume, picture, and up to two other papers.',
      "When a suggestion comes in, put it in the Inbox. Write who it is from, with their name and phone, then file it as a new suggestion. A WhatsApp text goes to Original resume and Resume. A WhatsApp picture goes to Photo.",
      "Open the suggestion and work through it. Read the Original resume or Resume, check the Photo, make your Reference calls, use the Notes box, set a To-do, and move the suggestion through the stages as you decide.",
    ],
  },
  {
    title: "The menu",
    items: [
      "Dashboard – Your home page. See what needs your attention and add a child or suggestion.",
      "Inbox – A holding box for suggestions that just arrived. Check each one, say who it came from, and file it as a suggestion.",
      "Shidduchim – All your suggestions in one list, grouped by stage. Open one to see everything about it.",
      "Shadchanim – Your address book of shadchanim, with contact details, suggestions, and reminders.",
      "To-dos – Everything you promised yourself to do, with due dates.",
      "Reminders – A calm list of overdue and upcoming to-dos, plus the reference people you still need to call.",
      "Settings – Your account, family members, notifications, and privacy.",
    ],
  },
  {
    title: "The tabs on a suggestion",
    items: [
      "Overview – The stage, who suggested it, the shadchan, and the To-do box.",
      "Original resume – The resume file exactly as it was sent, to look at or zoom in.",
      "Resume – The same resume read into tidy sections, with the file versions.",
      "Photo – The picture or pictures that came with the suggestion.",
      "Medical – Private health information. Only parents and self-managers can see this.",
      "Files – Any other papers saved for this suggestion, not the resume.",
      "Reference calls – People to call about this person. See call status. Call, text, or WhatsApp from here.",
      "External links – Saved web addresses, each with an optional label.",
      "Notes – Your written notes about this suggestion. The Notes box lets you choose Type, Write with pen, or Upload paper notes.",
      "To-dos – Things to do for this suggestion, with due dates and the red reminder bell.",
      "Activity – An automatic history of moves and calls. Read only.",
      "Discussions – Private message threads about this suggestion between the people involved.",
    ],
  },
  {
    title: "Stages, in plain words",
    items: [
      "New – Just arrived. You have not decided anything.",
      "Look-into – You are checking it out, including reference calls and questions.",
      "Not-sure – Not decided yet. You can come back to it.",
      "For-sure-not – A clear no, decided early.",
      "Yes / Unsure / No – Your final answer after looking into it.",
      "Made a mistake. You can undo a move for 10 seconds, or use Move back one step later.",
    ],
  },
];
