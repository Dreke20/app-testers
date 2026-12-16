(function () {
  var ERRORS = {
    sign_in_required: "Sign in to continue.",
    confirm_you_are_18: "Confirm that you are 18 or older before continuing.",
    play_email_required: "Add the Google account you use on the Play Store.",
    play_email_invalid: "That Play Store email doesn’t look valid.",
    display_name_length: "Use a display name between 2 and 40 characters.",
    not_enough_points: "You don’t have enough points for that.",
    already_queued: "You are already waiting or in a group.",
    app_not_approved: "That app is not approved yet.",
    app_not_editable: "This app can’t be edited right now.",
    checklist_incomplete: "Tick every setup step before you submit.",
    no_ratings_or_reviews: "Listings and feedback can’t ask for a Play rating or review.",
    already_checked_in: "You already checked in for this app today.",
    assignment_not_open: "That app isn’t assigned to you in a running group.",
    outside_test_window: "Today is outside this group’s 14 days.",
    not_your_assignment: "That test isn’t assigned to you.",
    not_your_app: "That app isn’t yours.",
    already_reviewed: "That note was already reviewed.",
    quick_test_daily_cap: "You can submit one quick test a day.",
    quick_test_period_cap: "You can submit 4 quick tests in 14 days.",
    quick_test_too_short: "Usage access shows this app was open for less than 3 minutes.",
    quick_test_not_for_group_app: "Quick tests are for apps outside your current group.",
    not_your_own_app: "You can’t quick-test your own app.",
    no_self_invite: "You can’t use your own invite link.",
    already_invited: "This account already used an invite.",
    invite_before_joining: "Enter an invite before you join a group.",
    invite_not_found: "That invite link doesn’t match an account.",
    admin_only: "That page is for the admin account.",
    report_not_ready: "The draft opens after the group’s 14 days.",
    group_not_full: "A group needs at least 13 members before it can start.",
    group_size: "A group must have 13 to 15 members.",
    group_needs_an_app: "A group needs at least one app."
  };

  function explain(error) {
    var raw = "";
    if (error && typeof error === "object") raw = error.message || error.error_description || "";
    else raw = String(error || "");
    var key = raw.split("\n")[0].trim();
    if (ERRORS[key]) return ERRORS[key];
    Object.keys(ERRORS).forEach(function (name) {
      if (raw.indexOf(name) !== -1) key = name;
    });
    if (ERRORS[key]) return ERRORS[key];
    if (/provider is not enabled|unsupported provider|validation_failed/i.test(raw)) {
      return "Google sign-in isn’t connected yet. The rest of this page still works. The setup notes list the Google Cloud and Supabase steps.";
    }
    return raw || "Something went wrong.";
  }

  function h(tag, props, kids) {
    var node = document.createElement(tag);
    props = props || {};
    Object.keys(props).forEach(function (key) {
      var value = props[key];
      if (value == null || key === "class") return;
      if (key === "text") node.textContent = value;
      else if (key.indexOf("on") === 0 && typeof value === "function") node.addEventListener(key.slice(2), value);
      else node.setAttribute(key, value);
    });
    if (props.class) node.className = props.class;
    (kids || []).forEach(function (kid) {
      if (kid == null || kid === false) return;
      node.appendChild(typeof kid === "string" ? document.createTextNode(kid) : kid);
    });
    return node;
  }

  function clear(node) {
    while (node.firstChild) node.removeChild(node.firstChild);
  }

  function statusNode(message, kind) {
    return h("p", { class: "status " + (kind || ""), role: "status", text: message || "" });
  }

  function setAuthStatus(message, kind) {
    var node = document.getElementById("auth-status");
    if (!node) return;
    node.textContent = message || "";
    node.className = "status " + (kind || "");
  }

  function client() {
    return window.applabClient;
  }

  function redirectTo() {
    return location.origin + "/groups/";
  }

  function signIn() {
    var db = client();
    if (!db) {
      setAuthStatus("The sign-in library didn’t load. You can still read this page.", "err");
      return;
    }
    setAuthStatus("Opening Google…");
    db.auth.signInWithOAuth({
      provider: "google",
      options: { redirectTo: redirectTo(), queryParams: { prompt: "select_account" } }
    }).then(function (res) {
      if (res.error) setAuthStatus(explain(res.error), "err");
    });
  }

  function signOut() {
    var db = client();
    if (!db) return;
    db.auth.signOut().then(function () {
      location.href = redirectTo();
    });
  }

  function rpc(name, args) {
    return client().rpc(name, args || {}).then(function (res) {
      if (res.error) throw res.error;
      return res.data;
    });
  }

  function packageUrl(pkg) {
    if (!/^[a-zA-Z][a-zA-Z0-9_]*(\.[a-zA-Z][a-zA-Z0-9_]*)+$/.test(pkg || "")) return "";
    return "https://play.google.com/store/apps/details?id=" + encodeURIComponent(pkg);
  }

  function field(label, control) {
    return h("label", { class: "field" }, [label, control]);
  }

  function checklistBox(name, text) {
    return h("label", { class: "field check" }, [
      h("input", { type: "checkbox", name: name }),
      h("span", { text: text })
    ]);
  }

  function reasonLabel(reason) {
    var names = {
      signup: "Starting points",
      list_app: "Listed an app in a group",
      list_refund: "Refund before the group started",
      finish_app: "Finished testing an app",
      feedback: "Approved feedback",
      tester_start: "Tester-only group started",
      tester_finish: "Finished a group as a tester",
      invite_inviter: "Invite bonus",
      invite_invitee: "Invite bonus",
      quick_test: "Approved quick test",
      admin_adjustment: "Admin adjustment",
      invite_reversal: "Invite bonus reversed"
    };
    return names[reason] || reason;
  }

  function bindSignIn(root) {
    (root || document).querySelectorAll(".js-sign-in").forEach(function (button) {
      if (button.dataset.bound) return;
      button.dataset.bound = "1";
      button.addEventListener("click", function (event) {
        event.preventDefault();
        signIn();
      });
    });
  }

  function signedOutNote() {
    return h("p", { class: "fine", text: "Google sign-in is not connected until the setup steps are done. This page still loads." });
  }

  function renderHome(session) {
    var banner = document.getElementById("session-banner");
    if (!banner) return;
    clear(banner);
    if (!session) return;
    var email = (session.user && (session.user.email || session.user.user_metadata && session.user.user_metadata.email)) || "your Google account";
    banner.appendChild(h("div", { class: "callout" }, [
      h("p", { text: "Signed in as " + email + "." }),
      h("div", { class: "row" }, [
        h("a", { class: "btn btn-primary", href: "dashboard/", "data-track-event": "groups-dashboard" }, ["Open the dashboard"]),
        h("button", { class: "btn", type: "button", onclick: signOut }, ["Sign out"])
      ])
    ]));
    maybeClaim();
  }

  function maybeClaim() {
    var code = window.applabRef || "";
    if (!code) return;
    rpc("my_dashboard").then(function (data) {
      if (!data || !data.profile || !data.profile.age_confirmed || !data.profile.play_email) return;
      return rpc("claim_invite", { p_code: code }).then(function () {
        try { sessionStorage.removeItem("applab-ref"); } catch (err) {}
        window.applabRef = "";
      }, function (error) {
        if (/already_invited|invite_before_joining|no_self_invite/.test(error.message || "")) return;
      });
    }).catch(function () {});
  }

  function refreshConfig() {
    var db = client();
    if (!db) return;
    db.from("economy_config").select("*").eq("id", 1).maybeSingle().then(function (res) {
      if (res.error || !res.data) return;
      document.querySelectorAll("[data-cfg]").forEach(function (node) {
        var key = node.getAttribute("data-cfg");
        if (res.data[key] != null) node.textContent = String(res.data[key]);
      });
      document.querySelectorAll("[data-kofi]").forEach(function (node) {
        if (res.data.kofi_url) node.setAttribute("href", res.data.kofi_url);
      });
    });
  }

  function renderDashboard() {
    var root = document.getElementById("screen");
    clear(root);
    root.appendChild(h("p", { class: "muted", text: "Loading your group…" }));
    rpc("my_dashboard").then(function (data) {
      clear(root);
      root.appendChild(dashboardView(data));
    }).catch(function (error) {
      clear(root);
      root.appendChild(statusNode(explain(error), "err"));
    });
  }

  function dashboardView(data) {
    var box = h("div");
    var profile = data.profile || {};
    box.appendChild(h("div", { class: "row" }, [
      h("h1", { text: "Your group" }),
      h("span", { class: "pill", text: (data.balance || 0) + " points" })
    ]));
    box.appendChild(h("p", { class: "fine", text: "Points have no cash value. They can’t be bought, sold, or transferred, and nothing here rewards a Play rating or review." }));

    if (data.membership && (data.membership.my_status === "warned" || data.membership.my_status === "inactive")) {
      var warning = data.membership.my_status === "inactive"
        ? "You have missed more than one day in a row. One more missed day removes you from the group. Unfinished apps don’t earn points."
        : "You missed a day. Open each assigned app and check in today.";
      box.appendChild(h("div", { class: "callout" }, [
        h("strong", { text: data.membership.my_status === "inactive" ? "Inactive" : "Missed day" }),
        h("p", { text: warning })
      ]));
    }

    box.appendChild(profileCard(profile, data));
    if (profile.age_confirmed && profile.play_email) {
      box.appendChild(membershipCard(data));
      box.appendChild(todayCard(data));
      box.appendChild(appsCard(data));
      box.appendChild(inboxCard(data));
      box.appendChild(quickCard(data));
      box.appendChild(inviteCard(data));
    }
    box.appendChild(h("div", { class: "row" }, [
      h("a", { class: "btn", href: "../points/" }, ["Points ledger"]),
      h("a", { class: "btn", href: "../report/" }, ["14-day report"]),
      profile.is_admin ? h("a", { class: "btn", href: "../admin/" }, ["Admin"]) : null,
      h("button", { class: "btn", type: "button", onclick: signOut }, ["Sign out"])
    ]));
    box.appendChild(deleteCard());
    return box;
  }

  function profileCard(profile, data) {
    var form = h("form", { class: "stack" });
    var name = h("input", { name: "display_name", required: "required", maxlength: "40", value: profile.display_name || "" });
    var email = h("input", { name: "play_email", type: "email", required: "required", value: profile.play_email || "", autocomplete: "email" });
    var age = h("input", { type: "checkbox", name: "age" });
    if (profile.age_confirmed) age.checked = true;
    var reminders = h("input", { type: "checkbox", name: "reminders" });
    reminders.checked = profile.reminders_enabled !== false;
    var note = statusNode("");
    form.appendChild(field("Display name", name));
    form.appendChild(field("Google account on the Play Store", email));
    form.appendChild(h("p", { class: "fine", text: "This can be a different Google account from the one you used to sign in. Developers of apps you test can see it, because they need it to manage the closed test." }));
    form.appendChild(h("label", { class: "field check" }, [age, h("span", { text: "I am 18 or older." })]));
    form.appendChild(h("label", { class: "field check" }, [reminders, h("span", { text: "Keep reminder notes on this account. The Android app will use this later." })]));
    form.appendChild(h("button", { class: "btn btn-primary", type: "submit" }, ["Save profile"]));
    form.appendChild(note);
    form.addEventListener("submit", function (event) {
      event.preventDefault();
      note.textContent = "Saving…";
      rpc("save_profile", {
        p_display_name: name.value,
        p_play_email: email.value,
        p_age_confirmed: age.checked,
        p_reminders: reminders.checked
      }).then(function () {
        return maybeClaim();
      }).then(function () {
        renderDashboard();
      }).catch(function (error) {
        note.textContent = explain(error);
        note.className = "status err";
      });
    });
    var card = h("section", { class: "card" }, [
      h("h2", { text: "Profile" }),
      form
    ]);
    if (profile.play_email_flagged) {
      card.appendChild(h("p", { class: "fine", text: "This Play Store email is also on another account. An admin will review it. Invite bonuses are not paid while it is flagged." }));
    }
    return card;
  }

  function membershipCard(data) {
    var card = h("section", { class: "card" }, [h("h2", { text: "Group" })]);
    var membership = data.membership;
    var queue = data.queue;
    if (membership) {
      var when = membership.group_status === "running"
        ? "Day " + membership.day_number + " of " + data.config.group_days + ". Last day " + membership.end_date + "."
        : "Forming. " + membership.member_count + " members, " + membership.app_count + " apps. It starts on its own at " + data.config.group_max + ". An admin can start it once it has " + data.config.group_min + ".";
      card.appendChild(h("p", { text: when }));
      card.appendChild(h("p", { class: "fine", text: "Your status: " + membership.my_status + (membership.missed_streak ? " · missed days in a row: " + membership.missed_streak : "") }));
      if (membership.group_status === "forming" || membership.group_status === "running") {
        var leave = h("button", { class: "btn", type: "button" }, ["Leave group"]);
        leave.addEventListener("click", function () {
          var refund = membership.group_status === "forming" ? " You get the listing points back." : " The listing points are not returned after the group starts.";
          if (!window.confirm("Leave this group?" + refund)) return;
          rpc("leave_group").then(renderDashboard).catch(function (error) {
            card.appendChild(statusNode(explain(error), "err"));
          });
        });
        card.appendChild(leave);
      }
    } else if (queue) {
      card.appendChild(h("p", { text: queue.app_name ? "Waiting with " + queue.app_name + "." : "Waiting as a tester, with no app of your own." }));
      card.appendChild(h("p", { class: "fine", text: "A group opens when at least " + data.config.group_min + " people are waiting and starts on its own at " + data.config.group_max + "." }));
      var cancel = h("button", { class: "btn", type: "button" }, ["Leave the queue"]);
      cancel.addEventListener("click", function () {
        rpc("leave_group").then(renderDashboard).catch(function (error) {
          card.appendChild(statusNode(explain(error), "err"));
        });
      });
      card.appendChild(cancel);
    } else {
      card.appendChild(h("p", { text: "You are not in a group." }));
      var joinTester = h("button", { class: "btn", type: "button", "data-track-event": "groups-join-tester" }, ["Join the queue as a tester"]);
      joinTester.addEventListener("click", function () {
        rpc("join_queue", { p_app_id: null }).then(renderDashboard).catch(function (error) {
          card.appendChild(statusNode(explain(error), "err"));
        });
      });
      card.appendChild(h("p", { class: "fine", text: "Tester-only spots don’t cost points. You earn " + data.config.tester_start_points + " when your first group starts and " + data.config.tester_finish_points + " if you finish every assigned app." }));
      card.appendChild(joinTester);
    }
    return card;
  }

  function todayCard(data) {
    var card = h("section", { class: "card" }, [h("h2", { text: "Today" })]);
    var items = data.today || [];
    if (!items.length) {
      card.appendChild(h("p", { class: "muted", text: "No apps to check in today. A running group will list them here." }));
      return card;
    }
    card.appendChild(h("p", { class: "fine", text: "A web check-in is self-reported. The server stamps the day. The Android app can later send usage access, and a day is verified only after 30 seconds in the foreground." }));
    items.forEach(function (item) {
      var block = h("div", { class: "card" });
      block.appendChild(h("h3", { text: item.app_name }));
      block.appendChild(h("p", { class: "fine", text: item.package_name + " · " + item.days_done + " days checked in" }));
      if (item.test_notes) block.appendChild(h("p", { text: item.test_notes }));
      var links = h("div", { class: "row" });
      links.appendChild(h("a", { class: "btn", href: item.opt_in_url, target: "_blank", rel: "noopener noreferrer", "data-track-event": "groups-opt-in" }, ["Opt in on Play"]));
      var store = packageUrl(item.package_name);
      if (store) links.appendChild(h("a", { class: "btn", href: store, target: "_blank", rel: "noopener noreferrer", "data-track-event": "groups-install" }, ["Install from Play"]));
      if (item.google_group_url) links.appendChild(h("a", { class: "btn", href: item.google_group_url, target: "_blank", rel: "noopener noreferrer" }, ["Tester Google Group"]));
      block.appendChild(links);
      if (item.checked_in) {
        block.appendChild(h("p", { class: "pill good", text: item.verified ? "Checked in · verified" : "Checked in · self-reported" }));
      } else if (item.app_status === "paused") {
        block.appendChild(h("p", { text: "This app is paused. You aren’t penalized for missing it." }));
      } else {
        var button = h("button", { class: "btn btn-primary", type: "button" }, ["I opened this app today"]);
        button.addEventListener("click", function () {
          button.disabled = true;
          rpc("record_checkin", {
            p_assignment_id: item.assignment_id,
            p_source: "web",
            p_foreground_seconds: null,
            p_installed: null,
            p_usage_access_granted: false
          }).then(renderDashboard).catch(function (error) {
            button.disabled = false;
            block.appendChild(statusNode(explain(error), "err"));
          });
        });
        block.appendChild(button);
      }
      block.appendChild(feedbackForm(item.assignment_id));
      card.appendChild(block);
    });
    return card;
  }

  function feedbackForm(assignmentId) {
    var body = h("textarea", { maxlength: "2000", placeholder: "What did you try, and what broke or confused you? Don’t mention ratings or reviews." });
    var kind = h("select");
    [["bug", "Bug"], ["usability", "Usability"], ["idea", "Idea"], ["broken", "Can’t install or open"]].forEach(function (pair) {
      kind.appendChild(h("option", { value: pair[0], text: pair[1] }));
    });
    var device = h("input", { placeholder: "Pixel 7", maxlength: "80" });
    var android = h("input", { placeholder: "14", maxlength: "40" });
    var note = statusNode("");
    var form = h("form", { class: "stack" }, [
      h("h3", { text: "Feedback" }),
      field("Kind", kind),
      field("What happened", body),
      field("Device", device),
      field("Android version", android),
      h("button", { class: "btn", type: "submit" }, ["Send feedback"]),
      note
    ]);
    form.addEventListener("submit", function (event) {
      event.preventDefault();
      rpc("submit_feedback", {
        p_assignment_id: assignmentId,
        p_kind: kind.value,
        p_body: body.value,
        p_device_model: device.value,
        p_android_version: android.value
      }).then(function () {
        note.textContent = "Sent. Points are added only if the developer approves a bug, usability, or idea note, and only once per app per day.";
        note.className = "status ok";
        body.value = "";
      }).catch(function (error) {
        note.textContent = explain(error);
        note.className = "status err";
      });
    });
    return form;
  }

  function appsCard(data) {
    var card = h("section", { class: "card" }, [h("h2", { text: "Your apps" })]);
    (data.my_apps || []).forEach(function (app) {
      var block = h("div", { class: "card" });
      block.appendChild(h("h3", { text: app.name }));
      block.appendChild(h("p", { class: "fine", text: app.package_name + " · " + app.status }));
      if (app.review_note) block.appendChild(h("p", { text: "Review note: " + app.review_note }));
      if (app.status === "approved" && !data.queue && !data.membership) {
        var join = h("button", { class: "btn btn-primary", type: "button" }, ["Spend " + data.config.list_cost + " points to join the queue"]);
        join.addEventListener("click", function () {
          rpc("join_queue", { p_app_id: app.id }).then(renderDashboard).catch(function (error) {
            block.appendChild(statusNode(explain(error), "err"));
          });
        });
        block.appendChild(join);
      }
      if (app.status === "draft" || app.status === "changes_requested") {
        var submit = h("button", { class: "btn", type: "button" }, ["Submit for review"]);
        submit.addEventListener("click", function () {
          rpc("submit_app", { p_app_id: app.id }).then(renderDashboard).catch(function (error) {
            block.appendChild(statusNode(explain(error), "err"));
          });
        });
        block.appendChild(submit);
      }
      card.appendChild(block);
    });
    card.appendChild(appForm(data));
    return card;
  }

  function appForm() {
    var name = h("input", { required: "required", maxlength: "80" });
    var pkg = h("input", { required: "required", placeholder: "com.example.app" });
    var opt = h("input", { required: "required", placeholder: "https://play.google.com/apps/testing/com.example.app" });
    var group = h("input", { required: "required", value: "https://groups.google.com/g/dirtysouth-app-lab-testers" });
    var description = h("textarea", { required: "required", maxlength: "2000" });
    var notes = h("textarea", { required: "required", maxlength: "2000", placeholder: "What should a tester try on the first open?" });
    var note = statusNode("");
    var form = h("form", { class: "stack" }, [
      h("h3", { text: "Add an app" }),
      h("p", { class: "fine", text: "Dreke approves each listing by hand. Google alone decides production access. Don’t ask for ratings or reviews." }),
      field("App name", name),
      field("Package name", pkg),
      field("Play closed-test opt-in link", opt),
      field("Tester Google Group", group),
      field("Short description", description),
      field("What to test", notes),
      h("p", { class: "fine", text: "Setup checklist. Google’s closed-test page is the source for these steps." }),
      checklistBox("added_group", "I added the tester Google Group on the closed testing track."),
      checklistBox("countries", "The test is available in the countries testers are in."),
      checklistBox("rolled_out", "I rolled out a release on that track."),
      checklistBox("sent_for_review", "I sent the release for review, if Play Console asked for it."),
      h("p", { class: "fine", text: "If Play says “App not found” or “not available in your country,” the usual cause is the group, the account, the country list, or a release that isn’t rolled out yet." }),
      h("button", { class: "btn btn-primary", type: "submit", "data-track-event": "groups-add-app" }, ["Save draft"]),
      note
    ]);
    form.addEventListener("submit", function (event) {
      event.preventDefault();
      var checklist = {};
      ["added_group", "countries", "rolled_out", "sent_for_review"].forEach(function (key) {
        checklist[key] = form.querySelector('[name="' + key + '"]').checked;
      });
      rpc("create_app", {
        p_name: name.value,
        p_package_name: pkg.value.trim(),
        p_opt_in_url: opt.value.trim(),
        p_google_group_url: group.value.trim(),
        p_description: description.value,
        p_test_notes: notes.value,
        p_checklist: checklist
      }).then(function () {
        renderDashboard();
      }).catch(function (error) {
        note.textContent = explain(error);
        note.className = "status err";
      });
    });
    return form;
  }

  function inboxCard(data) {
    var card = h("section", { class: "card" }, [h("h2", { text: "Feedback on your apps" })]);
    var rows = data.inbox || [];
    if (!rows.length) {
      card.appendChild(h("p", { class: "muted", text: "No feedback yet." }));
    }
    rows.forEach(function (item) {
      var block = h("div", { class: "card" });
      block.appendChild(h("h3", { text: item.app_name + " · " + item.kind }));
      block.appendChild(h("p", { text: item.body }));
      block.appendChild(h("p", { class: "fine", text: (item.tester_name || "Tester") + " · " + (item.device_model || "") + " " + (item.android_version || "") + " · " + item.status }));
      if (item.status === "new") {
        var row = h("div", { class: "row" });
        ["approved", "rejected"].forEach(function (decision) {
          var button = h("button", { class: "btn", type: "button" }, [decision === "approved" ? "Approve" : "Reject"]);
          button.addEventListener("click", function () {
            rpc("approve_feedback", { p_feedback_id: item.id, p_decision: decision }).then(renderDashboard).catch(function (error) {
              block.appendChild(statusNode(explain(error), "err"));
            });
          });
          row.appendChild(button);
        });
        block.appendChild(row);
        block.appendChild(h("p", { class: "fine", text: "Approving a bug, usability, or idea note pays 2 points, once per app per day. A broken-app report pays nothing. Don’t approve a note that asks for a rating or review." }));
      }
      card.appendChild(block);
    });
    var change = h("textarea", { placeholder: "What you changed after the feedback" });
    var appPick = h("select");
    (data.my_apps || []).forEach(function (app) {
      appPick.appendChild(h("option", { value: app.id, text: app.name }));
    });
    if ((data.my_apps || []).length) {
      var form = h("form", { class: "stack" }, [
        h("h3", { text: "Change log" }),
        field("App", appPick),
        field("What changed", change),
        h("button", { class: "btn", type: "submit" }, ["Add to the change log"])
      ]);
      form.addEventListener("submit", function (event) {
        event.preventDefault();
        rpc("add_change", { p_app_id: appPick.value, p_body: change.value }).then(function () {
          change.value = "";
          form.appendChild(statusNode("Saved.", "ok"));
        }).catch(function (error) {
          form.appendChild(statusNode(explain(error), "err"));
        });
      });
      card.appendChild(form);
    }
    return card;
  }

  function quickCard(data) {
    var card = h("section", { class: "card" }, [h("h2", { text: "Quick tests" })]);
    card.appendChild(h("p", { class: "fine", text: "A quick test is one short pass on an app that is not in your current group. Use it for at least 3 minutes and write what you tried. The developer approves it. 15 points, at most 1 a day and 4 in 14 days. It never replaces a group check-in, and it never asks for a rating or review." }));
    (data.quick_to_review || []).forEach(function (item) {
      var block = h("div", { class: "card" });
      block.appendChild(h("h3", { text: item.app_name }));
      block.appendChild(h("p", { text: item.report }));
      block.appendChild(h("p", { class: "fine", text: (item.tester_name || "Tester") + (item.verified ? " · usage access shows at least 3 minutes" : " · no usage-access check") }));
      var row = h("div", { class: "row" });
      ["approved", "rejected"].forEach(function (decision) {
        var button = h("button", { class: "btn", type: "button" }, [decision === "approved" ? "Approve" : "Reject"]);
        button.addEventListener("click", function () {
          rpc("approve_quick_test", { p_id: item.id, p_decision: decision }).then(renderDashboard).catch(function (error) {
            block.appendChild(statusNode(explain(error), "err"));
          });
        });
        row.appendChild(button);
      });
      block.appendChild(row);
      card.appendChild(block);
    });
    var apps = data.quick_apps || [];
    if (!apps.length) {
      card.appendChild(h("p", { class: "muted", text: "No other approved apps are waiting for a quick test." }));
      return card;
    }
    var pick = h("select");
    apps.forEach(function (app) {
      pick.appendChild(h("option", { value: app.id, text: app.name }));
    });
    var report = h("textarea", { minlength: "40", maxlength: "4000", placeholder: "What you tried, what worked, and what was confusing." });
    var device = h("input", { placeholder: "Pixel 7" });
    var android = h("input", { placeholder: "14" });
    var note = statusNode("");
    var form = h("form", { class: "stack" }, [
      field("App", pick),
      field("Report", report),
      field("Device", device),
      field("Android version", android),
      h("button", { class: "btn btn-primary", type: "submit" }, ["Submit quick test"]),
      note
    ]);
    form.addEventListener("submit", function (event) {
      event.preventDefault();
      rpc("submit_quick_test", {
        p_app_id: pick.value,
        p_report: report.value,
        p_device_model: device.value,
        p_android_version: android.value,
        p_foreground_seconds: null,
        p_usage_access_granted: false
      }).then(function () {
        note.textContent = "Submitted. It earns points only if the developer approves it.";
        note.className = "status ok";
        report.value = "";
      }).catch(function (error) {
        note.textContent = explain(error);
        note.className = "status err";
      });
    });
    card.appendChild(form);
    return card;
  }

  function inviteCard(data) {
    var link = location.origin + "/groups/?ref=" + (data.invite_code || "");
    var card = h("section", { class: "card" }, [
      h("h2", { text: "Invite link" }),
      h("p", { text: link }),
      h("p", { class: "fine", text: "After the invited person finishes a full group, you each get " + data.config.invite_points + " points. An account can be invited once. You can’t invite yourself. You are paid for at most " + data.config.invite_monthly_cap + " people a month. The invited person is still paid if you are over the cap. Invite links never mention ratings or reviews." })
    ]);
    var copy = h("button", { class: "btn", type: "button" }, ["Copy link"]);
    copy.addEventListener("click", function () {
      if (navigator.clipboard && navigator.clipboard.writeText) {
        navigator.clipboard.writeText(link).then(function () {
          copy.textContent = "Copied";
        });
      }
    });
    card.appendChild(copy);
    return card;
  }

  function deleteCard() {
    var note = statusNode("");
    var button = h("button", { class: "btn btn-danger", type: "button" }, ["Delete my account"]);
    button.addEventListener("click", function () {
      if (!window.confirm("Delete your App Lab Groups account? Your profile, points, check-ins, and feedback are removed. This can’t be undone.")) return;
      rpc("delete_my_account").then(function () {
        return client().auth.signOut();
      }).then(function () {
        location.href = redirectTo();
      }).catch(function (error) {
        note.textContent = explain(error);
        note.className = "status err";
      });
    });
    return h("section", { class: "card" }, [
      h("h2", { text: "Delete account" }),
      h("p", { class: "fine", text: "This removes the Groups account and the data stored for it. Points are wiped. Apps you listed in a live group are paused and your name is taken off them. A public request page is also at /delete-account/ if you can’t sign in." }),
      button,
      note
    ]);
  }

  function renderPoints() {
    var root = document.getElementById("screen");
    clear(root);
    root.appendChild(h("p", { class: "muted", text: "Loading your points…" }));
    rpc("my_ledger").then(function (data) {
      clear(root);
      var table = h("table", { class: "rules" }, [
        h("thead", {}, [h("tr", {}, [h("th", { text: "When" }), h("th", { text: "Reason" }), h("th", { text: "Points" })])])
      ]);
      var body = h("tbody");
      (data.entries || []).forEach(function (entry) {
        var when = entry.created_at ? new Date(entry.created_at).toLocaleString() : "";
        body.appendChild(h("tr", {}, [
          h("td", { text: when }),
          h("td", { text: reasonLabel(entry.reason) }),
          h("td", { text: (entry.delta > 0 ? "+" : "") + entry.delta })
        ]));
      });
      table.appendChild(body);
      root.appendChild(h("div", {}, [
        h("h1", { text: (data.balance || 0) + " points" }),
        h("p", { class: "fine", text: "Points have no cash value. They are only for joining a testing group. They are never for ratings or reviews." }),
        data.entries && data.entries.length ? table : h("p", { class: "muted", text: "No points movements yet." }),
        h("p", {}, ["Invite link: ", location.origin + "/groups/?ref=" + (data.invite_code || "")]),
        h("a", { class: "btn", href: "../dashboard/" }, ["Back to the dashboard"])
      ]));
    }).catch(function (error) {
      clear(root);
      root.appendChild(statusNode(explain(error), "err"));
    });
  }

  function renderAdmin() {
    var root = document.getElementById("screen");
    clear(root);
    root.appendChild(h("p", { class: "muted", text: "Loading the review queue…" }));
    rpc("admin_board").then(function (data) {
      clear(root);
      var box = h("div");
      box.appendChild(h("h1", { text: "Review" }));
      box.appendChild(h("p", { class: "fine", text: (data.waiting || 0) + " people waiting for a group." }));
      (data.submitted || []).forEach(function (app) {
        var block = h("div", { class: "card" });
        block.appendChild(h("h2", { text: app.name }));
        block.appendChild(h("p", { class: "fine", text: (app.owner_name || "") + " · " + (app.owner_email || "") }));
        block.appendChild(h("p", { text: app.package_name }));
        block.appendChild(h("p", {}, [h("a", { href: app.opt_in_url, target: "_blank", rel: "noopener noreferrer" }, ["Opt-in link"])]));
        block.appendChild(h("p", { text: app.description }));
        block.appendChild(h("p", { text: app.test_notes }));
        var note = h("textarea", { placeholder: "Note to the developer" });
        var row = h("div", { class: "row" });
        [["approved", "Approve"], ["changes_requested", "Request changes"], ["rejected", "Reject"]].forEach(function (pair) {
          var button = h("button", { class: pair[0] === "approved" ? "btn btn-primary" : "btn", type: "button" }, [pair[1]]);
          button.addEventListener("click", function () {
            rpc("admin_review_app", { p_app_id: app.id, p_decision: pair[0], p_note: note.value }).then(renderAdmin).catch(function (error) {
              block.appendChild(statusNode(explain(error), "err"));
            });
          });
          row.appendChild(button);
        });
        block.appendChild(note);
        block.appendChild(row);
        box.appendChild(block);
      });
      if (!(data.submitted || []).length) box.appendChild(h("p", { class: "muted", text: "No apps are waiting for review." }));
      (data.groups || []).forEach(function (group) {
        var block = h("div", { class: "card" });
        block.appendChild(h("h2", { text: group.status + " group" }));
        block.appendChild(h("p", { text: group.members + " members, " + group.apps + " apps, " + group.warnings + " warnings or removals." }));
        if (group.start_date) block.appendChild(h("p", { class: "fine", text: group.start_date + " to " + group.end_date }));
        if (group.status === "forming") {
          var start = h("button", { class: "btn btn-primary", type: "button" }, ["Start group"]);
          start.addEventListener("click", function () {
            rpc("admin_start_group", { p_group_id: group.id }).then(renderAdmin).catch(function (error) {
              block.appendChild(statusNode(explain(error), "err"));
            });
          });
          var cancel = h("button", { class: "btn", type: "button" }, ["Cancel and refund"]);
          cancel.addEventListener("click", function () {
            rpc("admin_cancel_group", { p_group_id: group.id }).then(renderAdmin).catch(function (error) {
              block.appendChild(statusNode(explain(error), "err"));
            });
          });
          block.appendChild(h("div", { class: "row" }, [start, cancel]));
        }
        box.appendChild(block);
      });
      (data.flagged_profiles || []).forEach(function (person) {
        box.appendChild(h("p", { text: "Flagged Play email: " + person.display_name + " · " + person.play_email }));
      });
      (data.deletion_requests || []).forEach(function (request) {
        var block = h("div", { class: "card" });
        block.appendChild(h("p", { text: request.email }));
        block.appendChild(h("p", { text: request.note || "" }));
        var done = h("button", { class: "btn", type: "button" }, ["Mark the request done"]);
        done.addEventListener("click", function () {
          rpc("admin_complete_deletion", { p_id: request.id }).then(renderAdmin);
        });
        block.appendChild(done);
        box.appendChild(block);
      });
      root.appendChild(box);
    }).catch(function (error) {
      clear(root);
      root.appendChild(statusNode(explain(error), "err"));
    });
  }

  function renderReport() {
    var root = document.getElementById("screen");
    clear(root);
    root.appendChild(h("p", { class: "muted", text: "Loading reports…" }));
    rpc("my_dashboard").then(function (dash) {
      var apps = (dash.my_apps || []).filter(function (app) {
        return app.status === "approved" || app.status === "paused";
      });
      if (!apps.length) {
        clear(root);
        root.appendChild(h("p", { text: "Approve an app and run a group before a report has anything to show." }));
        return;
      }
      var params = new URLSearchParams(location.search);
      var selected = params.get("app") || apps[0].id;
      return rpc("app_report", { p_app_id: selected }).then(function (report) {
        clear(root);
        root.appendChild(reportView(apps, selected, report, dash));
      });
    }).catch(function (error) {
      clear(root);
      root.appendChild(statusNode(explain(error), "err"));
    });
  }

  function reportView(apps, selected, report, dash) {
    var box = h("div");
    box.appendChild(h("h1", { text: "14-day report" }));
    box.appendChild(h("p", { class: "callout", text: "Draft: check every fact before you submit. Google alone decides production access. The continuous-day count is an estimate from check-ins. Confirm opted-in testers in Play Console." }));
    var pick = h("select");
    apps.forEach(function (app) {
      var option = h("option", { value: app.id, text: app.name });
      if (app.id === selected) option.selected = true;
      pick.appendChild(option);
    });
    pick.addEventListener("change", function () {
      location.search = "?app=" + encodeURIComponent(pick.value);
    });
    box.appendChild(field("App", pick));
    if (!report.group_id) {
      box.appendChild(h("p", { text: "This app isn’t in a running or finished group yet." }));
      return box;
    }
    box.appendChild(h("p", { text: report.tester_count + " testers assigned. " + report.testers_with_all_days + " have a check-in on every day so far. " + report.verified_days + " verified days, " + report.self_reported_days + " self-reported." }));
    box.appendChild(h("p", { class: "fine", text: report.estimate_note || "" }));
    var legend = h("div", { class: "legend" });
    [["verified", "Verified"], ["self-reported", "Self-reported"], ["missed", "Missed"], ["broken", "Broken"], ["open", "Open"]].forEach(function (pair) {
      legend.appendChild(h("span", {}, [h("i", { class: "mark " + pair[0] }), " " + pair[1]]));
    });
    box.appendChild(legend);
    var table = h("table", { class: "day-grid" });
    var head = h("tr", {}, [h("th", { text: "Tester" })]);
    var firstDays = (report.people[0] && report.people[0].days) || [];
    firstDays.forEach(function (day) {
      head.appendChild(h("th", { text: String(day.day).slice(5) }));
    });
    table.appendChild(h("thead", {}, [head]));
    var body = h("tbody");
    (report.people || []).forEach(function (person) {
      var row = h("tr", {}, [h("th", { text: person.display_name || "Tester" })]);
      (person.days || []).forEach(function (day) {
        row.appendChild(h("td", {}, [h("i", { class: "mark " + day.state, title: day.state })]));
      });
      body.appendChild(row);
    });
    table.appendChild(body);
    box.appendChild(h("div", { class: "grid-scroll" }, [table]));
    box.appendChild(h("h2", { text: "Feedback" }));
    (report.feedback || []).forEach(function (item) {
      box.appendChild(h("p", {}, [h("strong", { text: item.kind + " · " + item.status + ". " }), item.body]));
    });
    box.appendChild(h("h2", { text: "Changes you logged" }));
    (report.changes || []).forEach(function (item) {
      box.appendChild(h("p", { text: item }));
    });
    var draft = report.edited || report.draft || {};
    var closed = h("textarea", { text: draft.closed_test || "" });
    closed.value = draft.closed_test || "";
    var about = h("textarea");
    about.value = draft.app || "";
    var ready = h("textarea");
    ready.value = draft.readiness || "";
    var note = statusNode("");
    var draftButton = h("button", { class: "btn", type: "button" }, ["Draft answers"]);
    draftButton.addEventListener("click", function () {
      draftButton.disabled = true;
      note.textContent = "Drafting from this app’s check-ins, feedback, and change log. Names and emails are not sent.";
      draftAnswers(selected).then(function (result) {
        closed.value = result.closed_test || "";
        about.value = result.app || "";
        ready.value = result.readiness || "";
        note.textContent = "Draft: check every fact before you submit. Source: " + (result.source || "template") + ".";
        note.className = "status ok";
        draftButton.disabled = false;
      }).catch(function (error) {
        note.textContent = explain(error);
        note.className = "status err";
        draftButton.disabled = false;
      });
    });
    var save = h("button", { class: "btn btn-primary", type: "button" }, ["Save my edits"]);
    save.addEventListener("click", function () {
      rpc("save_report_edits", {
        p_app_id: selected,
        p_edited: { closed_test: closed.value, app: about.value, readiness: ready.value }
      }).then(function () {
        note.textContent = "Edits saved separately from the draft.";
        note.className = "status ok";
      }).catch(function (error) {
        note.textContent = explain(error);
        note.className = "status err";
      });
    });
    box.appendChild(h("h2", { text: "Production-access answers" }));
    box.appendChild(h("p", { class: "fine", text: "These three boxes match the parts Google asks about: the closed test, the app, and production readiness. A blank marked [fill in] is waiting for you. Don’t send the draft until you have checked it." }));
    box.appendChild(field("About your closed test", closed));
    box.appendChild(field("About your app", about));
    box.appendChild(field("About production readiness", ready));
    box.appendChild(h("div", { class: "row" }, [draftButton, save]));
    box.appendChild(note);
    var result = h("select");
    [["approved", "Approved"], ["more_testing", "Asked to keep testing"], ["rejected", "Rejected"]].forEach(function (pair) {
      var option = h("option", { value: pair[0], text: pair[1] });
      if (report.outcome && report.outcome.result === pair[0]) option.selected = true;
      result.appendChild(option);
    });
    var outcomeNote = h("textarea");
    outcomeNote.value = (report.outcome && report.outcome.note) || "";
    var outcomeStatus = statusNode("");
    var outcomeForm = h("form", { class: "stack" }, [
      h("h2", { text: "What Play decided" }),
      field("Result", result),
      field("Note", outcomeNote),
      h("button", { class: "btn", type: "submit" }, ["Save outcome"]),
      outcomeStatus
    ]);
    outcomeForm.addEventListener("submit", function (event) {
      event.preventDefault();
      rpc("record_outcome", { p_app_id: selected, p_result: result.value, p_note: outcomeNote.value }).then(function () {
        outcomeStatus.textContent = "Saved.";
        outcomeStatus.className = "status ok";
      }).catch(function (error) {
        outcomeStatus.textContent = explain(error);
        outcomeStatus.className = "status err";
      });
    });
    box.appendChild(outcomeForm);
    if (dash && dash.my_testers) {
      box.appendChild(h("h2", { text: "Testers" }));
      dash.my_testers.filter(function (tester) { return tester.app_name; }).forEach(function (tester) {
        box.appendChild(h("p", { class: "fine", text: tester.display_name + " · " + tester.play_email + " · " + tester.status }));
      });
    }
    return box;
  }

  function localTemplate(report) {
    var feedback = (report.feedback || []).map(function (item) {
      return item.kind + ": " + item.body;
    }).join(" ");
    var changes = (report.changes || []).join(" ");
    return {
      closed_test: "Recruiting: [fill in]. Testers assigned in App Lab Groups: " + report.tester_count + ". Testers with a check-in on every recorded day: " + report.testers_with_all_days + " (estimate; confirm in Play Console). Verified days: " + report.verified_days + ". Self-reported days: " + report.self_reported_days + ". Feedback summary: " + (feedback || "[fill in]") + ".",
      app: "Target audience: [fill in]. What the app is for: [fill in]. Estimated installs in the first year: [fill in].",
      readiness: "Changes from the test: " + (changes || "[fill in]") + ". Why it is ready: [fill in].",
      source: "template",
      notice: "Draft: check every fact before you submit."
    };
  }

  function draftAnswers(appId) {
    var db = client();
    return db.auth.getSession().then(function (res) {
      var session = res.data.session;
      if (!session) throw new Error("sign_in_required");
      return fetch(window.APPLAB_GROUPS.url + "/functions/v1/draft-report", {
        method: "POST",
        headers: {
          Authorization: "Bearer " + session.access_token,
          apikey: window.APPLAB_GROUPS.key,
          "Content-Type": "application/json"
        },
        body: JSON.stringify({ app_id: appId })
      });
    }).then(function (response) {
      return response.json().then(function (body) {
        if (!response.ok) throw new Error((body && body.error) || "draft_failed");
        return body.draft;
      });
    });
  }

  function renderDelete() {
    var form = document.getElementById("delete-form");
    if (!form || form.dataset.bound) return;
    form.dataset.bound = "1";
    form.addEventListener("submit", function (event) {
      var db = client();
      if (!db) return;
      event.preventDefault();
      var note = document.getElementById("delete-status");
      var email = form.email.value.trim();
      var message = form.note.value.trim();
      note.textContent = "Sending…";
      rpc("request_account_deletion", { p_email: email, p_note: message }).then(function () {
        note.textContent = "Request saved. If you can sign in, use Delete my account on the dashboard to wipe the data now.";
        note.className = "status ok";
        form.reset();
      }).catch(function (error) {
        note.textContent = explain(error);
        note.className = "status err";
      });
    });
    var now = document.getElementById("delete-now");
    if (!now) return;
    client().auth.getSession().then(function (res) {
      if (!res.data.session) return;
      now.hidden = false;
      now.addEventListener("click", function () {
        if (!window.confirm("Delete the signed-in Groups account and its data?")) return;
        rpc("delete_my_account").then(function () {
          return client().auth.signOut();
        }).then(function () {
          location.href = redirectTo();
        }).catch(function (error) {
          document.getElementById("delete-status").textContent = explain(error);
        });
      });
    });
  }

  var routedFor = null;

  function route(page, session) {
    var id = session && session.user ? session.user.id : "";
    if (routedFor === id + ":" + page && page !== "home") return;
    routedFor = id + ":" + page;
    if (page === "home") {
      renderHome(session);
      refreshConfig();
      return;
    }
    if (page === "delete") {
      renderDelete();
      return;
    }
    if (!session) return;
    if (page === "dashboard") renderDashboard();
    if (page === "points") renderPoints();
    if (page === "admin") renderAdmin();
    if (page === "report") renderReport();
  }

  function boot() {
    bindSignIn(document);
    var page = document.body.getAttribute("data-page") || "home";
    if (!window.supabase || !window.supabase.createClient || !window.APPLAB_GROUPS) {
      setAuthStatus("The sign-in library didn’t load. You can still read this page.", "err");
      return;
    }
    window.applabClient = window.supabase.createClient(window.APPLAB_GROUPS.url, window.APPLAB_GROUPS.key, {
      auth: {
        detectSessionInUrl: true,
        persistSession: true,
        autoRefreshToken: true,
        flowType: "pkce"
      }
    });
    client().auth.getSession().then(function (res) {
      if (res.error) setAuthStatus(explain(res.error), "err");
      route(page, res.data && res.data.session);
    });
    client().auth.onAuthStateChange(function (_event, session) {
      route(page, session);
    });
  }

  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", boot);
  else boot();
})();
