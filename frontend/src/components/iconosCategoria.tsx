/**
 * Dibujos de los iconos de categoría (clave = campo `icono` de la API), en la misma familia que
 * Icons.tsx. La lista de claves válidas vive en backend/reports/iconos_categorias.json (una sola
 * fuente de verdad); iconos.test.ts falla si aquí falta o sobra un dibujo.
 */
import { Icon, type IconProps } from './IconoBase'

export const CategoriaIcons = {
  bache: (p: IconProps) => (
    <Icon {...p}>
      <path d="M4 20 8 4M20 20 16 4M12 4v2.5M12 10v2.5" />
      <ellipse cx="12" cy="17" rx="3.5" ry="1.8" />
    </Icon>
  ),
  alumbrado: (p: IconProps) => (
    <Icon {...p}>
      <path d="M8 21h6M11 21V7a3 3 0 0 1 3-3h1.5" />
      <path d="M14 7h5l-1.5 3h-2Z" />
      <path d="M16.5 12.5v1.5M19.5 12l1 1M13.5 12l-1 1" />
    </Icon>
  ),
  agua: (p: IconProps) => (
    <Icon {...p}>
      <path d="M12 3.5s6 6.4 6 10.5a6 6 0 0 1-12 0c0-4.1 6-10.5 6-10.5Z" />
      <path d="M9.5 14.5a2.5 2.5 0 0 0 2.5 2.5" />
    </Icon>
  ),
  basura: (p: IconProps) => (
    <Icon {...p}>
      <path d="M4.5 7h15M9.5 7V4.5h5V7" />
      <path d="M6.5 7l1 13h9l1-13" />
      <path d="M10.5 11v5.5M13.5 11v5.5" />
    </Icon>
  ),
  'areas-verdes': (p: IconProps) => (
    <Icon {...p}>
      <path d="M12 21v-6" />
      <path d="M12 3.5c3.5 0 6 2.8 6 6.2 0 3-2.5 5.3-6 5.3s-6-2.3-6-5.3c0-3.4 2.5-6.2 6-6.2Z" />
      <path d="M12 15l-2.5-2.5M12 13l2.5-2.5" />
    </Icon>
  ),
  banqueta: (p: IconProps) => (
    <Icon {...p}>
      <path d="M3 19.5h18" />
      <path d="M3 15.5h7v4M10 15.5l3-3h8" />
      <circle cx="16" cy="5" r="1.5" />
      <path d="M16 7.5v3l-2 2M16 10.5l2 2" />
    </Icon>
  ),
  senal: (p: IconProps) => (
    <Icon {...p}>
      <path d="M12 21V3.5" />
      <path d="M12 5h6.5l2 2.5-2 2.5H12" />
      <path d="M12 12H5.5l-2 2.5 2 2.5H12" />
    </Icon>
  ),
  edificio: (p: IconProps) => (
    <Icon {...p}>
      <path d="M4.5 20.5h15M6 20.5V5.5l6-2 6 2v15" />
      <path d="M9.5 9h1M13.5 9h1M9.5 12.5h1M13.5 12.5h1M10.5 20.5v-4h3v4" />
    </Icon>
  ),
  otro: (p: IconProps) => (
    <Icon {...p}>
      <circle cx="12" cy="12" r="8.5" />
      <circle cx="8" cy="12" r="1" fill="currentColor" />
      <circle cx="12" cy="12" r="1" fill="currentColor" />
      <circle cx="16" cy="12" r="1" fill="currentColor" />
    </Icon>
  ),
}
