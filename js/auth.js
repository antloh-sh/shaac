// ─────────────────────────────────────────────
//  AUTH
// ─────────────────────────────────────────────
async function signIn() {
    const btn   = document.querySelector('#login-section button');
    const email = document.getElementById('email').value.trim();
    const password = document.getElementById('password').value;

    if (!email || !password) return showMsg("Please enter your email and password.", "error");

    btn.innerText = "Signing in...";
    btn.disabled  = true;

    try {
        const { error } = await supabaseClient.auth.signInWithPassword({ email, password });
        if (error) {
            showMsg(error.message, 'error');
            btn.innerText = "Sign In";
            btn.disabled  = false;
            return;
        }
        window.location.reload();
    } catch (err) {
        showMsg("An unexpected error occurred. Please try again.", "error");
        btn.innerText = "Sign In";
        btn.disabled  = false;
    }
}

async function sendResetEmail() {
    const email = document.getElementById('reset-email').value;
    if (!email) return showMsg("Please enter your email", "error");
    const redirectUrl = window.location.origin + window.location.pathname;
    const { error } = await supabaseClient.auth.resetPasswordForEmail(email, { redirectTo: redirectUrl });
    if (error) return showMsg(error.message, "error");
    showMsg("Reset link sent to your email!", "success");
}

async function updatePassword() {
    const newPassword = document.getElementById('new-password').value;
    if (newPassword.length < 6) return showMsg("Min 6 characters required", "error");

    const { data: userData, error } = await supabaseClient.auth.updateUser({ password: newPassword });
    if (error) return showMsg(error.message, "error");

    // Flip has_set_password flag now that a real password exists
    const userId = userData?.user?.id;
    if (userId) {
        const { error: flagError } = await supabaseClient
            .from('profiles')
            .update({ has_set_password: true })
            .eq('id', userId);
        if (flagError) {
            console.error("Failed to update has_set_password flag:", flagError.message);
            showMsg("Password set, but a setup step failed. Please contact your admin.", "error");
            return;
        }
    }

    isRecovering = false;
    showMsg("Password set successfully!", "success");
    await proceedToMainApp(userId);
}