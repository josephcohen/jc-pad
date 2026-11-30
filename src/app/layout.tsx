import type { Metadata } from "next";
import "./globals.css";

export const metadata: Metadata = {
  title: "EC Pad",
  description: "A quiet three-pane Markdown writing app.",
};

/** Apply the saved theme before first paint so there is no flash. */
const themeScript = `try{var t=JSON.parse(localStorage.getItem("ecpad.theme"));if(t==="light"||t==="dark")document.documentElement.dataset.theme=t}catch(e){}`;

export default function RootLayout({ children }: LayoutProps<"/">) {
  return (
    <html lang="en" suppressHydrationWarning>
      <head>
        <script dangerouslySetInnerHTML={{ __html: themeScript }} />
      </head>
      <body>{children}</body>
    </html>
  );
}
