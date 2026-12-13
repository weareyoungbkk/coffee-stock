# DB changes applied via Supabase (migrations): username_login, role_permissions
- users.username/contact_email; login email = 'u' + hex(lower(username)) + '@users.coffeestock.app'
- role_permissions(role,page,allowed); api() gates functions by page via _fn_page(); ADMIN always allowed.
