import { mountPicker } from './picker';
import '@fontsource-variable/inter/wght.css';
import '@fontsource-variable/jetbrains-mono/wght.css';
import '../styles/global.css';
import '../styles/guide.css';
import '../styles/story.css';
import '../styles/product.css';
import '../styles/palette.css';
import { startSite } from './navigation';
import { mountWorkspaceTour } from './workspace-tour';

startSite((page, signal, media) => {
  mountPicker(page, signal);
  return mountWorkspaceTour(page, signal, media);
});
