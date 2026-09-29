package com.example.logintesta;

import android.app.Activity;
import android.os.Bundle;
import android.text.InputType;
import android.view.autofill.AutofillManager;
import android.view.View;
import android.view.inputmethod.EditorInfo;
import android.widget.Button;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.Toast;

/**
 * Minimal login screen for autofill testing: explicit autofill hints on both
 * fields and a Login button that commits the autofill transaction so the
 * framework can offer a save prompt.
 */
public class MainActivity extends Activity {
    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);

        LinearLayout layout = new LinearLayout(this);
        layout.setOrientation(LinearLayout.VERTICAL);
        int pad = (int) (24 * getResources().getDisplayMetrics().density);
        layout.setPadding(pad, pad, pad, pad);

        EditText user = new EditText(this);
        user.setHint("Username");
        user.setAutofillHints(EditText.AUTOFILL_HINT_USERNAME);
        user.setInputType(InputType.TYPE_CLASS_TEXT);

        EditText pass = new EditText(this);
        pass.setHint("Password");
        pass.setAutofillHints(EditText.AUTOFILL_HINT_PASSWORD);
        pass.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_PASSWORD);
        pass.setImeOptions(EditorInfo.IME_ACTION_DONE);

        Button login = new Button(this);
        login.setText("Login");
        login.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                // Hide the form first: NexxPass attaches SaveInfo with
                // FLAG_SAVE_ON_ALL_VIEWS_INVISIBLE, so the framework only
                // requests a save once every tracked view is invisible.
                user.setVisibility(View.INVISIBLE);
                pass.setVisibility(View.INVISIBLE);
                AutofillManager afm = getSystemService(AutofillManager.class);
                if (afm != null) {
                    afm.commit();
                }
                Toast.makeText(MainActivity.this, "Login submitted", Toast.LENGTH_SHORT).show();
            }
        });

        layout.addView(user);
        layout.addView(pass);
        layout.addView(login);
        setContentView(layout);
    }
}
