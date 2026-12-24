export type AppNotification = {
  id: string;
  kind: "approval" | "result" | "task" | "question" | "order" | "reminder";
  title: string;
  body: string | null;
  href: string;
  created_at: string;
  read_at: string | null;
};
