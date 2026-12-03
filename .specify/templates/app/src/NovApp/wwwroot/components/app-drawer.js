// Slide-over drawer (<app-drawer drawer-id="x" heading="Title">content</app-drawer>).
// Same component as <app-dialog>, styled as a right-hand panel and light-dismissable.
import { AppDialog } from './app-dialog.js';

class AppDrawer extends AppDialog {
  static kind = 'drawer';
  static lightDismiss = true;
}

if (!customElements.get('app-drawer')) customElements.define('app-drawer', AppDrawer);
