int own(void);
int inherited(void);
int shared(void) { return own() + inherited(); }
