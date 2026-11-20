import { render, screen } from "@testing-library/react";
import { expect, test } from "vitest";
import { App } from "./App";

test("shows the testnet-only warning", () => {
  render(<App />);
  expect(screen.getByRole("alert").textContent).toContain("Not audited");
});
