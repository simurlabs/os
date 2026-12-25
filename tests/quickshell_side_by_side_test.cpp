// ADR 0327: the polkit agent's plan for a fingerprint and a password at
// once (sidebyside.hpp, from packaging/quickshell/side-by-side.patch),
// walked through each way a request can go. Built and run by
// tests/quickshell_side_by_side_test.sh with the standard library alone.
#include <cstdio>
#include <random>
#include <string>
#include <vector>

#include "sidebyside.hpp"

using namespace qs::service::polkit::sidebyside;
using A = Action;

static int pass = 0, fail = 0;
static void ok(const char* name, bool cond) {
	if (cond) pass++;
	else {
		fail++;
		std::printf("FAIL %s\n", name);
	}
}
static bool same(const std::vector<A>& got, const std::vector<A>& want) { return got == want; }

int main() {
	{
		Plan p;
		ok("one probe begins", same(p.begin(), {{A::Start, 1}}));
		ok("no reader: its question makes it the password's, nothing else starts", same(p.onRequest(1), {}));
		ok("... it is the password", p.password() == 1 && p.reader() == 0);
		ok("... a message after it is the password's (supplementary)", same(p.onMessage(1, false), {}) && p.role(1) == Role::Password);
		ok("a wrong password: said, and a new probe", same(p.onCompleted(1, false, false), {{A::PasswordFailed, 1}, {A::Start, 2}}));
		ok("... no reader appears from it", p.reader() == 0 && !p.readerStopped());
		p.onRequest(2);
		ok("the right password: granted, nothing left", same(p.onCompleted(2, true, false), {{A::Succeed, 2}}) && p.running() == 0);
	}
	{
		Plan p;
		p.begin();
		ok("a reader: its first word a message, and the password's conversation starts beside it",
		   same(p.onMessage(1, false), {{A::Start, 2}}));
		ok("... 1 reads, 2 asks", p.reader() == 1 && p.password() == 2 && p.role(2) == Role::Password);
		ok("... the password's question starts nothing more", same(p.onRequest(2), {}));
		ok("a finger not known: the reader keeps reading", same(p.onMessage(1, true), {}) && p.reader() == 1);
		ok("a wrong password: said, a new password conversation, the reader untouched",
		   same(p.onCompleted(2, false, false), {{A::PasswordFailed, 2}, {A::Start, 3}}) && p.reader() == 1);
		ok("the finger: granted, and the password's conversation cancelled first",
		   same(p.onCompleted(1, true, false), {{A::Cancel, 3}, {A::Succeed, 1}}) && p.running() == 0);
	}
	{
		Plan p;
		p.begin();
		p.onMessage(1, false);
		p.onRequest(2);
		ok("the password first: granted, the reader cancelled first",
		   same(p.onCompleted(2, true, false), {{A::Cancel, 1}, {A::Succeed, 2}}) && p.running() == 0);
	}
	{
		Plan p;
		p.begin();
		p.onMessage(1, false);
		p.onRequest(2);
		ok("a reader that gave up quietly (timed out): cancelled, and a new probe reads",
		   same(p.onRequest(1), {{A::Cancel, 1}, {A::Start, 3}}));
		ok("... the new probe reads again; the password's conversation stays the one",
		   same(p.onMessage(3, false), {}) && p.reader() == 3 && p.password() == 2);
		ok("... and when that one gives up quietly too, another",
		   same(p.onRequest(3), {{A::Cancel, 3}, {A::Start, 4}}));
	}
	{
		Plan p;
		p.begin();
		p.onMessage(1, false);
		p.onRequest(2);
		p.onRequest(1);              // gave up quietly, probe 3
		ok("a probe that finds no reader (the device gone): cancelled, the reader stopped",
		   same(p.onRequest(3), {{A::Cancel, 3}, {A::ReaderStopped, 0}}) && p.readerStopped());
		ok("... the password still asked", p.password() == 2 && p.role(2) == Role::Password);
	}
	{
		Plan p;
		p.begin();
		p.onMessage(1, false);
		p.onRequest(2);
		p.onMessage(1, true);
		ok("a reader that said an error and gave up (too many tries): cancelled and stopped, no new probe",
		   same(p.onRequest(1), {{A::Cancel, 1}, {A::ReaderStopped, 0}}) && p.readerStopped() && p.running() == 1);
		ok("... the password still works", same(p.onCompleted(2, true, false), {{A::Succeed, 2}}));
	}
	{
		Plan p;
		p.begin();
		p.onMessage(1, false);
		p.onRequest(2);
		int id = 1, probes = 1;
		while (true) {
			auto acts = p.onRequest(id);
			if (acts.size() == 2 && acts[1].kind == A::Start) {
				id = acts[1].id;
				probes++;
				p.onMessage(id, false);
			} else {
				ok("a reader timing out again and again: at most kMaxProbes probes, then stopped",
				   probes == Plan::kMaxProbes && same(acts, {{A::Cancel, id}, {A::ReaderStopped, 0}}));
				break;
			}
			if (probes > 10) {
				ok("bounded", false);
				break;
			}
		}
	}
	{
		Plan p;
		p.begin();
		p.onMessage(1, false);
		p.onRequest(2);
		ok("a reader whose stack failed without a password: stopped; the password stays",
		   same(p.onCompleted(1, false, false), {{A::ReaderStopped, 0}}) && p.password() == 2);
	}
	{
		Plan p;
		p.begin();
		p.onMessage(1, false);
		ok("cancel: every conversation still running", same(p.cancelAll(), {{A::Cancel, 1}, {A::Cancel, 2}}) && p.running() == 0);
		ok("... and a cancelled one's end does nothing", same(p.onCompleted(1, false, true), {}));
		ok("begin again (another person chosen): one probe, ids fresh", same(p.begin(), {{A::Start, 3}}) && !p.readerStopped());
	}
	{
		Plan p;
		p.begin();
		p.onMessage(1, false);
		p.onRequest(2);
		p.onCompleted(2, false, false); // a wrong password: 3 asks now
		ok("a stray message from the password's conversation never makes a second reader",
		   same(p.onMessage(3, false), {}) && p.reader() == 1 && p.role(3) == Role::Password);
	}
	{
		Plan p;
		p.begin();
		ok("a probe refused before it asked anything: no wrong password said, and once more",
		   same(p.onCompleted(1, false, false), {{A::Start, 2}}));
		ok("... refused again before asking: PAM refuses the request, nothing more started (Greptile on #384)",
		   same(p.onCompleted(2, false, false), {{A::Refused, 2}}) && p.refused() && p.running() == 0);
	}
	{
		// Greptile on #384: a locked account (pam_faillock requisite) says
		// why and ends, before any reader or question.
		Plan p;
		p.begin();
		ok("(Greptile on #384) an error first is PAM saying why, never a reader",
		   same(p.onMessage(1, true), {}) && p.role(1) == Role::Password && p.reader() == 0);
		ok("... it ends with no question: once more", same(p.onCompleted(1, false, false), {{A::Start, 2}}));
		p.onMessage(2, true);
		ok("... and again: refused, nothing spins", same(p.onCompleted(2, false, false), {{A::Refused, 2}}) && p.running() == 0);
	}
	{
		Plan p;
		p.begin();
		p.onCompleted(1, false, false); // a passing error: probe 2
		p.onRequest(2);
		ok("a silent refusal then a question: the next wrong password is only a wrong password",
		   same(p.onCompleted(2, false, false), {{A::PasswordFailed, 2}, {A::Start, 3}}) && !p.refused());
	}
	{
		Plan p;
		p.begin();
		p.onMessage(1, false);
		ok("a reader beside a password refused twice before asking: everything cancelled, refused",
		   same(p.onCompleted(2, false, false), {{A::Start, 3}}) && same(p.onCompleted(3, false, false), {{A::Cancel, 1}, {A::Refused, 3}}) && p.running() == 0);
	}
	{
		// Greptile on #384: the reader stopped, a wrong password, and the
		// reader free again: the new probe reads, and the password gets a
		// conversation of its own; the card never waits on nothing.
		Plan p;
		p.begin();
		p.onMessage(1, false);
		p.onRequest(2);
		p.onMessage(1, true);
		p.onRequest(1); // too many tries: stopped
		ok("(Greptile on #384) the reader stopped", p.readerStopped() && p.password() == 2);
		ok("... a wrong password: said, and a probe", same(p.onCompleted(2, false, false), {{A::PasswordFailed, 2}, {A::Start, 3}}));
		ok("... the probe finds the reader free: it reads, and the password gets its own conversation",
		   same(p.onMessage(3, false), {{A::Start, 4}}) && p.reader() == 3 && p.password() == 4 && !p.readerStopped());
		ok("... so the password is asked", same(p.onRequest(4), {}) && p.role(4) == Role::Password && p.passwordReachable());
	}
	{
		// Every order of events, at random: until the request is granted,
		// cancelled or refused, some conversation will ask for the password, never two
		// readers, and nothing runs once it is over.
		std::mt19937 rng(20261226);
		int broken = 0, twoReaders = 0, leftRunning = 0, walks = 0;
		for (int walk = 0; walk < 20000; walk++) {
			Plan p;
			std::vector<int> live;
			auto apply = [&](const std::vector<A>& acts) {
				for (const auto& a: acts) {
					if (a.kind == A::Start) live.push_back(a.id);
					if (a.kind == A::Cancel)
						for (auto it = live.begin(); it != live.end(); ++it)
							if (*it == a.id) {
								live.erase(it);
								break;
							}
				}
			};
			apply(p.begin());
			bool over = false;
			for (int step = 0; step < 40 && !over && !live.empty(); step++) {
				const int id = live[rng() % live.size()];
				const int ev = static_cast<int>(rng() % 6);
				std::vector<A> acts;
				if (ev == 0) acts = p.onMessage(id, false);
				else if (ev == 1) acts = p.onMessage(id, true);
				else if (ev == 2) acts = p.onRequest(id);
				else if (ev == 3) {
					// The conversation ends, refused: it is no longer live.
					for (auto it = live.begin(); it != live.end(); ++it)
						if (*it == id) {
							live.erase(it);
							break;
						}
					acts = p.onCompleted(id, false, false);
				} else if (ev == 4 && rng() % 8 == 0) {
					for (auto it = live.begin(); it != live.end(); ++it)
						if (*it == id) {
							live.erase(it);
							break;
						}
					acts = p.onCompleted(id, true, false);
					over = true;
				} else if (ev == 5 && rng() % 16 == 0) {
					acts = p.cancelAll();
					over = true;
				} else continue;
				apply(acts);
				for (const auto& a: acts)
					if (a.kind == A::Refused) over = true;
				if (over) {
					if (p.running() != 0 || !live.empty()) leftRunning++;
					break;
				}
				int readers = 0;
				for (int x: live)
					if (p.role(x) == Role::Reader) readers++;
				if (readers > 1) twoReaders++;
				if (!p.passwordReachable() && !p.refused()) broken++;
			}
			walks++;
		}
		ok("random orders: the password can always be asked until the end", broken == 0);
		ok("random orders: never two readers", twoReaders == 0);
		ok("random orders: nothing left running once granted, cancelled or refused", leftRunning == 0);
		ok("random orders: walked", walks == 20000);
		if (broken || twoReaders || leftRunning) std::printf("broken %d, two readers %d, left %d\n", broken, twoReaders, leftRunning);
	}
	std::printf("side by side: %d passed, %d failed\n", pass, fail);
	return fail == 0 ? 0 : 1;
}
