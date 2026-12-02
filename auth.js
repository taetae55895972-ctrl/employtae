(function () {
  const form = document.querySelector("#account-form");
  const emailInput = document.querySelector("#account-email");
  const passwordInput = document.querySelector("#account-password");
  const signupButton = document.querySelector("#account-signup");
  const logoutButton = document.querySelector("#account-logout");
  const userLine = document.querySelector("#account-user");
  const note = document.querySelector("#account-note");
  if (!form || !emailInput || !passwordInput) return;

  function setNote(text) {
    note.textContent = text || "";
  }

  function showLoggedOut() {
    userLine.textContent = "";
    form.hidden = false;
    logoutButton.hidden = true;
  }

  function notifyAuth(user) {
    document.dispatchEvent(new CustomEvent("yeongdiri-auth", { detail: { user: user || null } }));
  }

  function showLoggedIn(user) {
    const email = user && user.email ? user.email : "";
    userLine.textContent = email ? "로그인됨: " + email : "";
    form.hidden = true;
    logoutButton.hidden = false;
    passwordInput.value = "";
    if (user && user.confirmed === false) {
      setNote("이메일 인증이 필요합니다. 메일함의 인증 링크를 누른 뒤 다시 로그인해 주세요.");
    }
  }

  async function refreshAccount() {
    try {
      const response = await fetch("/api/session");
      const data = await response.json().catch(() => ({}));
      if (data.user && data.user.email) showLoggedIn(data.user);
      else showLoggedOut();
    } catch (error) {
      showLoggedOut();
    }
  }

  async function sendAccount(path) {
    setNote("");
    const response = await fetch(path, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        email: emailInput.value.trim(),
        password: passwordInput.value
      })
    });
    const data = await response.json().catch(() => ({}));
    passwordInput.value = "";
    if (!response.ok) {
      setNote(data.error || "인증에 실패했습니다.");
      return;
    }
    if (data.user && data.user.email) showLoggedIn(data.user);
    else showLoggedOut();
    if (data.notice) setNote(data.notice);
    if (data.user && data.user.email) notifyAuth(data.user);
  }

  form.addEventListener("submit", (event) => {
    event.preventDefault();
    sendAccount("/api/login").catch(() => setNote("서버에 연결하지 못했습니다."));
  });

  signupButton.addEventListener("click", () => {
    if (!form.reportValidity()) return;
    sendAccount("/api/signup").catch(() => setNote("서버에 연결하지 못했습니다."));
  });

  logoutButton.addEventListener("click", () => {
    fetch("/api/logout", { method: "POST" })
      .then(() => {
        showLoggedOut();
        setNote("로그아웃했습니다.");
        notifyAuth(null);
      })
      .catch(() => setNote("서버에 연결하지 못했습니다."));
  });

  refreshAccount();
})();
