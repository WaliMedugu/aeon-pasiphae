import 'package:flutter/widgets.dart';
import 'package:lucide_icons_flutter/lucide_icons_300.dart';
import 'package:lucide_icons_flutter/lucide_icons_600.dart';

/// Pasiphae's icon set: Lucide (ISC), the set behind shadcn/ui. Weight 300 for
/// the thin-line look, 600 for the selected tab. One place to swap a glyph.
abstract final class Ic {
  // Navigation
  static const IconData home = LucideIcons300.house;
  static const IconData homeOn = LucideIcons600.house;
  static const IconData ask = LucideIcons300.sparkles;
  static const IconData askOn = LucideIcons600.sparkles;
  static const IconData activity = LucideIcons300.activity;
  static const IconData activityOn = LucideIcons600.activity;
  static const IconData profile = LucideIcons300.circleUser;
  static const IconData profileOn = LucideIcons600.circleUser;

  // Actions
  static const IconData settings = LucideIcons300.settings;
  static const IconData signOut = LucideIcons300.logOut;
  static const IconData mic = LucideIcons300.mic;
  static const IconData waveform = LucideIcons300.audioWaveform;
  static const IconData send = LucideIcons600.arrowUp;
  static const IconData stop = LucideIcons600.square;
  static const IconData play = LucideIcons300.play;
  static const IconData pause = LucideIcons300.pause;
  static const IconData pauseCircle = LucideIcons300.circlePause;
  static const IconData close = LucideIcons300.x;
  static const IconData back = LucideIcons300.arrowLeft;
  static const IconData chevron = LucideIcons300.chevronRight;
  static const IconData add = LucideIcons300.plus;
  static const IconData copy = LucideIcons300.copy;
  static const IconData refresh = LucideIcons300.rotateCw;
  static const IconData external = LucideIcons300.externalLink;
  static const IconData broom = LucideIcons300.eraser;
  static const IconData check = LucideIcons600.check;
  static const IconData search = LucideIcons300.search;

  // Things
  static const IconData eye = LucideIcons300.eye;
  static const IconData eyeOff = LucideIcons300.eyeOff;
  static const IconData user = LucideIcons300.user;
  static const IconData userOff = LucideIcons300.userMinus;
  static const IconData key = LucideIcons300.key;
  static const IconData graph = LucideIcons300.network;
  static const IconData hand = LucideIcons300.hand;
  static const IconData verified = LucideIcons300.badgeCheck;
  static const IconData bell = LucideIcons300.bell;
  static const IconData chat = LucideIcons300.messageCircleMore;
  static const IconData lock = LucideIcons300.lock;
  static const IconData shield = LucideIcons300.shieldCheck;
  static const IconData offline = LucideIcons300.cloudOff;
  static const IconData online = LucideIcons300.cloudCheck;
  static const IconData bolt = LucideIcons300.zap;
  static const IconData volume = LucideIcons300.volume1;
  static const IconData usb = LucideIcons300.usb;
  static const IconData sliders = LucideIcons300.slidersHorizontal;
  static const IconData tap = LucideIcons300.pointer;
  static const IconData scroll = LucideIcons300.arrowUpDown;
  static const IconData moon = LucideIcons300.moonStar;
  static const IconData reply = LucideIcons300.reply;
  static const IconData link = LucideIcons300.link;
  static const IconData keyboard = LucideIcons300.keyboard;
  static const IconData enter = LucideIcons300.cornerDownLeft;
  static const IconData hourglass = LucideIcons300.hourglass;
  static const IconData apps = LucideIcons300.layoutGrid;
  static const IconData warning = LucideIcons300.circleAlert;
  static const IconData note = LucideIcons300.notebookPen;
  static const IconData frame = LucideIcons300.scan;
  static const IconData dot = LucideIcons300.circle;
  static const IconData blocked = LucideIcons300.ban;
  static const IconData phone = LucideIcons300.smartphone;
  static const IconData list = LucideIcons300.listChecks;
  static const IconData appWindow = LucideIcons300.appWindow;
}
