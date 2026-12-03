import { CallHandler, ExecutionContext } from '@nestjs/common';
import { Reflector } from '@nestjs/core';
import { lastValueFrom, of, throwError } from 'rxjs';
import { AuditInterceptor } from './audit.interceptor';
import { AuditService } from './audit.service';

describe('AuditInterceptor', () => {
  const record = jest.fn().mockResolvedValue(undefined);
  const audit = { record } as unknown as AuditService;
  const reflector = new Reflector();

  const contextFor = (req: object) =>
    ({
      getHandler: () => undefined,
      switchToHttp: () => ({ getRequest: () => req }),
    }) as unknown as ExecutionContext;
  const handler = (body: unknown): CallHandler => ({ handle: () => of(body) });

  beforeEach(() => record.mockClear());

  it('skips routes without an audit action', async () => {
    jest.spyOn(reflector, 'get').mockReturnValue(undefined);
    const interceptor = new AuditInterceptor(reflector, audit);

    await lastValueFrom(interceptor.intercept(contextFor({}), handler({})));

    expect(record).not.toHaveBeenCalled();
  });

  it('records the actor, the resource and the id from the route or the body', async () => {
    jest.spyOn(reflector, 'get').mockReturnValue('product.create');
    const interceptor = new AuditInterceptor(reflector, audit);
    const req = { user: { id: 'u1' }, params: {}, ip: '10.0.0.1' };

    const body = await lastValueFrom(
      interceptor.intercept(contextFor(req), handler({ id: 7n })),
    );

    expect(body).toEqual({ id: 7n });
    expect(record).toHaveBeenCalledWith({
      actorId: 'u1',
      action: 'product.create',
      resource: 'product',
      resourceId: '7',
      ip: '10.0.0.1',
    });
  });

  it('records nothing when the handler fails', async () => {
    jest.spyOn(reflector, 'get').mockReturnValue('product.delete');
    const interceptor = new AuditInterceptor(reflector, audit);

    await expect(
      lastValueFrom(
        interceptor.intercept(contextFor({ params: { id: '1' } }), {
          handle: () => throwError(() => new Error('boom')),
        }),
      ),
    ).rejects.toThrow('boom');
    expect(record).not.toHaveBeenCalled();
  });
});
