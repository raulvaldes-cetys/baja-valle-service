import { SetMetadata } from '@nestjs/common';

export const AUDIT_ACTION = 'auditAction';

/** `action` con la forma "recurso.verbo", p. ej. "product.update". */
export const Audit = (action: string) => SetMetadata(AUDIT_ACTION, action);
