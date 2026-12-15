// Which brain a request gets: the rule must be strict about "quick" (a wrong one is the costly mistake).
import { test } from "node:test";
import assert from "node:assert/strict";
import { classify, routeFor } from "../src/route.ts";

const size = (m, followUp = false) => classify(m, followUp);

test("one obvious action is quick", () => {
  for (const m of ["open TikTok", "Open WhatsApp", "go back", "scroll down", "what's on my screen", "please open Spotify"]) assert.equal(size(m), "quick", m);
});

test("anything that sends, pays or deletes is never quick", () => {
  for (const m of ["open WhatsApp and message Milo", "send Milo hi", "delete this", "open my bank and pay rent"]) assert.notEqual(size(m), "quick", m);
});

test("ordinary requests are normal", () => {
  for (const m of ["what are my tasks today", "message Milo that I'm running late", "check if Juanita replied", "yes", "ok"]) assert.equal(size(m), "normal", m);
});

test("many parts, both devices or open-ended goals are big", () => {
  for (const m of [
    "find me clients",
    "follow up my leads",
    "check my email, then reply to Juanita and add it to my tasks",
    "copy the invoice from my laptop and send it from my phone",
    "message everyone in the group",
  ])
    assert.equal(size(m), "big", m);
});

test("an answer or a 'continue' is never quick, however short", () => {
  assert.equal(size("open TikTok", true), "normal");
  assert.equal(size("the second one", true), "normal");
  assert.equal(size("continue"), "normal");
});

test("routes: quick uses the small model without the advisor; big thinks more", () => {
  const env = {};
  assert.deepEqual(routeFor("quick", env), { size: "quick", model: "claude-haiku-5-5", effort: "low", advise: false });
  assert.deepEqual(routeFor("normal", env), { size: "normal", model: "claude-sonnet-5-5", effort: "low", advise: true });
  assert.deepEqual(routeFor("big", env), { size: "big", model: "claude-sonnet-5-5", effort: "medium", advise: true });
  // An explicit model override is respected: quick requests stay on it.
  assert.equal(routeFor("quick", { ASSISTANT_MODEL: "claude-opus-5-5" }).model, "claude-opus-5-5");
});

test("drawing gets more thought", () => {
  assert.equal(size("draw an artistic face in my notes"), "big");
  assert.equal(size("sketch a cat"), "big");
  assert.equal(size("open notes"), "quick");
});
